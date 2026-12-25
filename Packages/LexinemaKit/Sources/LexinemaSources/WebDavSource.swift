import Foundation
import LexinemaCore

/// Errors thrown by `WebDavSource`.
public struct WebDavError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public let statusCode: Int?

    public init(_ message: String, statusCode: Int? = nil) {
        self.message = message
        self.statusCode = statusCode
    }

    public var description: String {
        if let statusCode {
            return "WebDavError(HTTP \(statusCode)): \(message)"
        }
        return "WebDavError: \(message)"
    }
}

/// WebDAV media source using `HTTPTransport` (`PROPFIND` + `XMLParser`).
/// Port of `lib/sources/webdav_source.dart`.
public final class WebDavSource: MediaSource, Sendable {
    public let config: SourceConfig
    private let transport: any HTTPTransport
    private let log: AppLog?
    public static let subsystem = "lexinema.source.webdav"

    public init(
        config: SourceConfig,
        transport: (any HTTPTransport)? = nil,
        log: AppLog? = nil
    ) {
        self.config = config
        self.transport = transport ?? URLSessionHTTPTransport()
        self.log = log
    }

    private var normalizedBase: String {
        Self.normalizeBase(config.address)
    }

    public static func normalizeBase(_ raw: String) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { return base }
        if !base.hasPrefix("http://") && !base.hasPrefix("https://") {
            base = "http://\(base)"
        }
        while base.hasSuffix("/") {
            base.removeLast()
        }
        return base
    }

    private var authHeaders: [String: String] {
        guard !config.username.isEmpty || !config.password.isEmpty else { return [:] }
        let raw = "\(config.username):\(config.password)"
        let encoded = Data(raw.utf8).base64EncodedString()
        return ["Authorization": "Basic \(encoded)"]
    }

    public func list(_ path: String) async throws -> [RemoteEntry] {
        guard let baseURL = URL(string: normalizedBase) else {
            throw WebDavError("Invalid WebDAV base URL: \(config.address)")
        }
        let targetURL = Self.mergedURL(base: baseURL, entryPath: path.isEmpty ? "/" : path)
        var headers = authHeaders
        headers["Depth"] = "1"
        headers["Content-Type"] = "application/xml; charset=utf-8"

        let propfindBody = """
        <?xml version="1.0" encoding="utf-8" ?>
        <D:propfind xmlns:D="DAV:">
          <D:prop>
            <D:resourcetype/>
            <D:getcontentlength/>
            <D:displayname/>
          </D:prop>
        </D:propfind>
        """
        let started = Date()
        let response: HTTPResponse
        do {
            response = try await transport.send(HTTPRequest(
                method: "PROPFIND",
                url: targetURL,
                headers: headers,
                body: Data(propfindBody.utf8)
            ))
        } catch {
            log?.warn(Self.subsystem, "source=\(config.id) PROPFIND \(targetURL.path) failed error=\(error)")
            throw error
        }
        let elapsed = Int((Date().timeIntervalSince(started) * 1000).rounded())
        if response.statusCode >= 400 {
            log?.warn(Self.subsystem, "source=\(config.id) PROPFIND \(targetURL.path) \(response.statusCode) (\(elapsed) ms)")
            throw WebDavError("PROPFIND failed", statusCode: response.statusCode)
        }
        log?.info(Self.subsystem, "source=\(config.id) PROPFIND \(targetURL.path) \(response.statusCode) (\(elapsed) ms)")

        let parsed = Self.parseMultiStatusXML(
            response.body,
            requestedPath: targetURL.path,
            requestedPathIsDecoded: true
        )
        return parsed.sorted(by: LocalSource.sortEntries)
    }

    public func openEntry(_ entry: RemoteEntry) async throws -> StreamTarget {
        guard let baseURL = URL(string: normalizedBase) else {
            throw WebDavError("Invalid WebDAV base URL: \(config.address)")
        }
        let finalURL = Self.mergedURL(base: baseURL, entryPath: entry.path)
        return StreamTarget(url: finalURL.absoluteString, headers: authHeaders)
    }

    /// Merges base URL path segments and entry path segments without duplicating the base prefix.
    public static func mergedURL(base: URL, entryPath: String) -> URL {
        let baseSegs = base.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        let decodedEntry = entryPath.removingPercentEncoding ?? entryPath
        let entrySegs = decodedEntry
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)

        let startsWithBase: Bool
        if !baseSegs.isEmpty && entrySegs.count >= baseSegs.count {
            startsWithBase = zip(baseSegs, entrySegs).allSatisfy { $0 == $1 }
        } else {
            startsWithBase = false
        }
        let mergedSegs = startsWithBase ? entrySegs : (baseSegs + entrySegs)

        var components = URLComponents(url: base, resolvingAgainstBaseURL: false) ?? URLComponents()
        if mergedSegs.isEmpty {
            components.path = "/"
        } else {
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/")
            let encoded = mergedSegs.map { seg in
                seg.addingPercentEncoding(withAllowedCharacters: allowed) ?? seg
            }
            components.percentEncodedPath = "/" + encoded.joined(separator: "/")
        }
        return components.url ?? base
    }

    /// Parses a WebDAV `207 Multi-Status` XML body into `[RemoteEntry]`, filtering out the requested directory itself.
    ///
    /// Set `requestedPathIsDecoded` to `true` when passing an already-decoded path (e.g. `URL.path`)
    /// so literal percent sequences like `%20` are not decoded a second time.
    public static func parseMultiStatusXML(
        _ data: Data,
        requestedPath: String = "/",
        requestedPathIsDecoded: Bool = false
    ) -> [RemoteEntry] {
        let delegate = WebDavXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else { return [] }

        let decodedRequest = requestedPathIsDecoded
            ? requestedPath
            : (requestedPath.removingPercentEncoding ?? requestedPath)
        let normalizedRequest = normalizePath(decodedRequest)

        var entries: [RemoteEntry] = []
        for item in delegate.items {
            guard let rawHref = item.href, !rawHref.isEmpty else { continue }
            let hrefPath: String
            if let url = URL(string: rawHref), url.scheme != nil {
                hrefPath = url.path
            } else {
                hrefPath = rawHref
            }
            let decodedPath = hrefPath.removingPercentEncoding ?? hrefPath
            let normalizedEntry = normalizePath(decodedPath)

            // Skip self-directory response.
            if normalizedEntry == normalizedRequest { continue }

            let name = decodedPath
                .split(separator: "/", omittingEmptySubsequences: true)
                .last
                .map(String.init) ?? ""
            if name.isEmpty || name == "." || name == ".." { continue }

            entries.append(RemoteEntry(
                path: decodedPath,
                name: name,
                isDir: item.isCollection,
                size: item.isCollection ? nil : item.contentLength
            ))
        }
        return entries
    }

    private static func normalizePath(_ path: String) -> String {
        let segs = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return "/" + segs.joined(separator: "/")
    }
}

private final class WebDavXMLParserDelegate: NSObject, XMLParserDelegate {
    struct Item {
        var href: String?
        var isCollection: Bool = false
        var contentLength: Int?
    }

    var items: [Item] = []
    private var currentItem: Item?
    private var currentElement: String = ""
    private var currentText: String = ""
    private var insideResourceType = false

    private static func localName(_ elementName: String) -> String {
        if let colon = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: colon)...]).lowercased()
        }
        return elementName.lowercased()
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = Self.localName(elementName)
        currentElement = local
        currentText = ""
        if local == "response" {
            currentItem = Item()
        } else if local == "resourcetype" {
            insideResourceType = true
        } else if local == "collection" && insideResourceType {
            currentItem?.isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = Self.localName(elementName)
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch local {
        case "href":
            if currentItem != nil && currentItem?.href == nil && !trimmed.isEmpty {
                currentItem?.href = trimmed
            }
        case "getcontentlength":
            if let len = Int(trimmed) {
                currentItem?.contentLength = len
            }
        case "resourcetype":
            insideResourceType = false
        case "response":
            if let item = currentItem {
                items.append(item)
            }
            currentItem = nil
        default:
            break
        }
        currentText = ""
    }
}
