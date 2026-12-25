import XCTest
import LexinemaCore
@testable import LexinemaSources

final class BasicSourcesTests: XCTestCase {
    // MARK: - MediaSource models

    func testMediaVersionSpecAndDisplayLabels() {
        let v4k = MediaVersion(
            id: "v1",
            name: "Main",
            streamRef: "http://h/v1",
            container: "mkv",
            videoCodec: "hevc",
            width: 3840,
            height: 2160
        )
        XCTAssertEqual(v4k.specLabel, "4K · HEVC · MKV")
        XCTAssertEqual(v4k.displayLabel, "Main (4K · HEVC · MKV)")

        let v1080 = MediaVersion(id: "v2", name: "", streamRef: "http://h/v2", container: "mp4", videoCodec: "h264", height: 1080)
        XCTAssertEqual(v1080.specLabel, "1080p · H264 · MP4")
        XCTAssertEqual(v1080.displayLabel, "1080p · H264 · MP4")

        let v720 = MediaVersion(id: "v3", name: "720p RIP", streamRef: "http://h/v3", height: 720)
        XCTAssertEqual(v720.specLabel, "720p")
        XCTAssertEqual(v720.displayLabel, "720p RIP")

        let v480 = MediaVersion(id: "v4", name: "", streamRef: "http://h/v4", height: 480)
        XCTAssertEqual(v480.specLabel, "480p")

        let empty = MediaVersion(id: "fallback-id", name: "", streamRef: "http://h/v5")
        XCTAssertEqual(empty.specLabel, "")
        XCTAssertEqual(empty.displayLabel, "fallback-id")
    }

    func testCatalogItemComputedProperties() {
        let v4k = MediaVersion(id: "1", name: "4K", streamRef: "u", height: 2160)
        let episode = CatalogItem(id: "e1", title: "Pilot", streamRef: "u", positionTicks: 1000, type: "Episode", mediaVersions: [v4k])
        XCTAssertTrue(episode.isEpisode)
        XCTAssertFalse(episode.isSeries)
        XCTAssertFalse(episode.isSeason)
        XCTAssertFalse(episode.isFolder)
        XCTAssertTrue(episode.hasResume)
        XCTAssertEqual(episode.primaryQualityBadge, "4K")

        let series = CatalogItem(id: "s1", title: "Show", streamRef: "u", type: "Series")
        XCTAssertTrue(series.isSeries)
        XCTAssertTrue(series.isFolder)
        XCTAssertFalse(series.hasResume)
        XCTAssertNil(series.primaryQualityBadge)

        let season = CatalogItem(id: "sn1", title: "S1", streamRef: "u", type: "Season")
        XCTAssertTrue(season.isSeason)
        XCTAssertTrue(season.isFolder)
    }

    func testCatalogQueryWireFormatAndActivity() {
        let def = CatalogQuery()
        XCTAssertEqual(def.filtersWire, "")
        XCTAssertEqual(def.sortOrderWire, "Ascending")
        XCTAssertFalse(def.isActive)

        let filtered = CatalogQuery(
            sortBy: "CommunityRating",
            ascending: false,
            genres: ["Sci-Fi"],
            years: [2024],
            officialRatings: ["PG-13"],
            playState: .unplayed,
            favoriteOnly: true
        )
        XCTAssertEqual(filtered.filtersWire, "IsUnplayed,IsFavorite")
        XCTAssertEqual(filtered.sortOrderWire, "Descending")
        XCTAssertTrue(filtered.isActive)

        let playedOnly = CatalogQuery(playState: .played)
        XCTAssertEqual(playedOnly.filtersWire, "IsPlayed")
        XCTAssertTrue(playedOnly.isActive)

        let page = CatalogPage(items: [CatalogItem(id: "1", title: "A", streamRef: "")], totalRecordCount: 2)
        XCTAssertTrue(page.hasMore)
        let lastPage = CatalogPage(items: [CatalogItem(id: "1", title: "A", streamRef: "")], totalRecordCount: 1)
        XCTAssertFalse(lastPage.hasMore)
    }

    func testCatalogPersonLocalizedTypeLabel() {
        let prev = S.currentLanguage
        defer { S.useLanguage(prev) }
        S.useLanguage(.simplifiedChinese)
        XCTAssertEqual(CatalogPerson(id: "1", name: "N", type: "Director").typeLabel, S.directorLabel)
        XCTAssertEqual(CatalogPerson(id: "2", name: "N", type: "Writer").typeLabel, S.writerLabel)
        XCTAssertEqual(CatalogPerson(id: "3", name: "N", type: "Producer").typeLabel, S.producerLabel)
        XCTAssertEqual(CatalogPerson(id: "4", name: "N", type: "GuestActor").typeLabel, S.guestActorLabel)
        XCTAssertEqual(CatalogPerson(id: "5", name: "N", type: "Actor").typeLabel, S.actorLabel)
        XCTAssertEqual(CatalogPerson(id: "6", name: "N", type: "Unknown").typeLabel, S.actorLabel)
    }

    func testMediaSourceDefaultProtocolExtensions() async throws {
        let source = LocalSource(config: SourceConfig(id: "l1", kind: .local, name: "L", address: "/tmp"))
        let views = try await source.catalogViews()
        let items = try await source.catalogItems(viewId: "v")
        let eps = try await source.catalogEpisodes(parentId: "s")
        let detail = try await source.itemDetail(itemId: "i")
        let similar = try await source.similarItems(itemId: "i")
        let person = try await source.personItems(personId: "p")
        let nextUp = try await source.nextUpItems()
        let page = try await source.catalogPage(parentId: "v", query: CatalogQuery())
        let segments = try await source.mediaSegments(itemId: "i")
        await source.close()

        XCTAssertTrue(views.isEmpty)
        XCTAssertTrue(items.isEmpty)
        XCTAssertTrue(eps.isEmpty)
        XCTAssertNil(detail)
        XCTAssertTrue(similar.isEmpty)
        XCTAssertTrue(person.isEmpty)
        XCTAssertTrue(nextUp.isEmpty)
        XCTAssertNil(page)
        XCTAssertTrue(segments.isEmpty)
    }

    // MARK: - LocalSource

    func testLocalSourceListsDirsFirstFiltersHiddenAndSortsCaseInsensitively() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_local_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("zebra"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Alpha"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: dir.appendingPathComponent("b.mkv"))
        try Data("hi".utf8).write(to: dir.appendingPathComponent("A.mp4"))
        try Data("secret".utf8).write(to: dir.appendingPathComponent(".hidden"))
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = LocalSource(config: SourceConfig(id: "loc", kind: .local, name: "Local", address: dir.path))
        let entries = try await source.list("")

        XCTAssertEqual(entries.map(\.name), ["Alpha", "zebra", "A.mp4", "b.mkv"])
        XCTAssertTrue(entries[0].isDir)
        XCTAssertNil(entries[0].size)
        XCTAssertFalse(entries[2].isDir)
        XCTAssertEqual(entries[2].size, 2)
        XCTAssertEqual(entries[3].size, 5)
        XCTAssertTrue(entries[2].playable)

        let target = try await source.openEntry(entries[2])
        XCTAssertTrue(target.isLocal)
        XCTAssertEqual(target.localPath, entries[2].path)
    }

    func testLocalSourceMultiRootListFromExtraJSON() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema_multi_\(UUID().uuidString)", isDirectory: true)
        let r1 = base.appendingPathComponent("Movies")
        let r2 = base.appendingPathComponent("Anime")
        try FileManager.default.createDirectory(at: r1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: r2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let jsonData = try JSONSerialization.data(withJSONObject: [r1.path, r2.path])
        let jsonStr = String(data: jsonData, encoding: .utf8)!
        let source = LocalSource(config: SourceConfig(
            id: "m1",
            kind: .local,
            name: "Multi",
            address: r1.path,
            extra: ["local_paths_json": jsonStr]
        ))

        let roots = try await source.list("")
        XCTAssertEqual(roots.map(\.name), ["Anime", "Movies"])
        XCTAssertTrue(roots.allSatisfy(\.isDir))
    }

    // MARK: - WebDavSource

    func testWebDavPropfindParsesNamespacesPercentEncodingAndFiltersSelf() async throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/dav/movies/</D:href>
            <D:propstat>
              <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
            </D:propstat>
          </D:response>
          <d:response>
            <d:href>/dav/movies/%E7%94%B5%E5%BD%B1%202024/</d:href>
            <d:propstat>
              <d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
            </d:propstat>
          </d:response>
          <response>
            <href>/dav/movies/%E9%98%BF%E5%87%A1%E8%BE%BE.mkv</href>
            <propstat>
              <prop>
                <resourcetype/>
                <getcontentlength>4096</getcontentlength>
              </prop>
            </propstat>
          </response>
        </D:multistatus>
        """
        let transport = MockHTTPTransport { req in
            XCTAssertEqual(req.method, "PROPFIND")
            XCTAssertEqual(req.headers["Depth"], "1")
            XCTAssertEqual(req.headers["Authorization"], "Basic \(Data("alice:p@ss".utf8).base64EncodedString())")
            return HTTPResponse(statusCode: 207, body: Data(xml.utf8))
        }
        let source = WebDavSource(
            config: SourceConfig(
                id: "w1",
                kind: .webdav,
                name: "NAS WebDAV",
                address: "https://nas.local/dav/",
                username: "alice",
                password: "p@ss"
            ),
            transport: transport
        )

        let entries = try await source.list("/movies")
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].name, "电影 2024")
        XCTAssertTrue(entries[0].isDir)
        XCTAssertNil(entries[0].size)
        XCTAssertEqual(entries[1].name, "阿凡达.mkv")
        XCTAssertFalse(entries[1].isDir)
        XCTAssertEqual(entries[1].size, 4096)

        // Verify base path deduplication on openEntry.
        let targetWithBase = try await source.openEntry(entries[1])
        XCTAssertEqual(targetWithBase.url, "https://nas.local/dav/movies/%E9%98%BF%E5%87%A1%E8%BE%BE.mkv")
        XCTAssertEqual(targetWithBase.headers["Authorization"], "Basic \(Data("alice:p@ss".utf8).base64EncodedString())")

        let targetWithoutBase = try await source.openEntry(RemoteEntry(path: "/other/video.mp4", name: "video.mp4", isDir: false))
        XCTAssertEqual(targetWithoutBase.url, "https://nas.local/dav/other/video.mp4")
    }

    func testWebDavNormalizeBaseAndErrorStatus() async throws {
        XCTAssertEqual(WebDavSource.normalizeBase("192.168.1.5:5005/"), "http://192.168.1.5:5005")
        XCTAssertEqual(WebDavSource.normalizeBase("https://example.com/dav///"), "https://example.com/dav")

        let transport = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 401, body: Data("Unauthorized".utf8))
        }
        let source = WebDavSource(
            config: SourceConfig(id: "w2", kind: .webdav, name: "DAV", address: "http://dav.local"),
            transport: transport
        )
        do {
            _ = try await source.list("/")
            XCTFail("Expected WebDavError")
        } catch let err as WebDavError {
            XCTAssertEqual(err.statusCode, 401)
        }
    }

    // MARK: - FtpSource

    func testFtpURLGenerationHandlesDefaultCustomPortIPv6AndEncoding() async throws {
        let s1 = FtpSource(config: SourceConfig(id: "f1", kind: .ftp, name: "FTP", address: "ftp.example.com", username: "u ser", password: "p@ss/word"))
        let t1 = try await s1.openEntry(RemoteEntry(path: "/电影/my video (1).mkv", name: "my video (1).mkv", isDir: false))
        XCTAssertEqual(t1.url, "ftp://u%20ser:p%40ss%2Fword@ftp.example.com/%E7%94%B5%E5%BD%B1/my%20video%20%281%29.mkv")

        let s2 = FtpSource(config: SourceConfig(id: "f2", kind: .ftp, name: "FTP", address: "::1", extra: ["port": "2121"]))
        let t2 = try await s2.openEntry(RemoteEntry(path: "/a.mp4", name: "a.mp4", isDir: false))
        XCTAssertEqual(t2.url, "ftp://[::1]:2121/a.mp4")

        let s3 = FtpSource(config: SourceConfig(id: "f3", kind: .ftp, name: "FTP", address: "[fe80::1]", extra: ["port": "21"]))
        let t3 = try await s3.openEntry(RemoteEntry(path: "/dir/file.mkv", name: "file.mkv", isDir: false))
        XCTAssertEqual(t3.url, "ftp://[fe80::1]/dir/file.mkv")
    }

    func testFtpPasvEpsvAndListingParsers() {
        XCTAssertEqual(FtpSource.parseEpsvPort("229 Entering Extended Passive Mode (|||54321|)"), 54321)
        XCTAssertNil(FtpSource.parseEpsvPort("229 invalid"))

        let pasv = FtpSource.parsePasvResponse("227 Entering Passive Mode (192,168,1,10,195,149)")
        XCTAssertEqual(pasv?.0, "192.168.1.10")
        XCTAssertEqual(pasv?.1, 195 * 256 + 149)

        let mlsd = """
        type=cdir;modify=20260101; .
        type=pdir;modify=20260101; ..
        type=dir;modify=20260101; Shows
        type=file;size=2048;modify=20260101; Movie 4K.mkv
        """
        let mlsdEntries = FtpSource.parseMlsd(mlsd)
        XCTAssertEqual(mlsdEntries.count, 2)
        XCTAssertEqual(mlsdEntries[0], .init(name: "Shows", isDir: true, size: nil))
        XCTAssertEqual(mlsdEntries[1], .init(name: "Movie 4K.mkv", isDir: false, size: 2048))

        let unixList = """
        total 16
        drwxr-xr-x 2 user group 4096 Dec 24 08:00 TV Shows
        -rw-r--r-- 1 user group 8192 Dec 24 08:01 My Film.mp4
        lrwxrwxrwx 1 user group   11 Dec 24 08:02 link.mkv -> target.mkv
        """
        let unixEntries = FtpSource.parseList(unixList)
        XCTAssertEqual(unixEntries.count, 3)
        XCTAssertEqual(unixEntries[0], .init(name: "TV Shows", isDir: true, size: nil))
        XCTAssertEqual(unixEntries[1], .init(name: "My Film.mp4", isDir: false, size: 8192))
        XCTAssertEqual(unixEntries[2], .init(name: "link.mkv", isDir: false, size: 11))

        let dosList = """
        12-24-26  10:00AM       <DIR>          Anime
        12-24-26  10:05AM                12345 ep01.mkv
        """
        let dosEntries = FtpSource.parseList(dosList)
        XCTAssertEqual(dosEntries.count, 2)
        XCTAssertEqual(dosEntries[0], .init(name: "Anime", isDir: true, size: nil))
        XCTAssertEqual(dosEntries[1], .init(name: "ep01.mkv", isDir: false, size: 12345))
    }

    func testFtpListFlowPrefersMlsdAndFallsBackToList() async throws {
        let mlsdData = Data("type=dir; Movies\ntype=file;size=999; test.mkv\n".utf8)
        let mockMlsd = MockFtpTransport(dataPayload: mlsdData) { cmd in
            switch cmd {
            case "USER anon": return FtpReply(code: 331, message: "331 Password")
            case "PASS secret": return FtpReply(code: 230, message: "230 Logged in")
            case "OPTS UTF8 ON": return FtpReply(code: 200, message: "200 OK")
            case "TYPE I": return FtpReply(code: 200, message: "200 Binary")
            case "CWD /media": return FtpReply(code: 250, message: "250 OK")
            case "EPSV": return FtpReply(code: 229, message: "229 (|||40001|)")
            case "MLSD": return FtpReply(code: 150, message: "150 Opening")
            case "QUIT": return FtpReply(code: 221, message: "221 Bye")
            default: return FtpReply(code: 500, message: "500 Unknown \(cmd)")
            }
        }
        let s1 = FtpSource(
            config: SourceConfig(id: "f1", kind: .ftp, name: "F1", address: "10.0.0.2", username: "anon", password: "secret"),
            transportFactory: { _, _ in mockMlsd }
        )
        let entries1 = try await s1.list("/media")
        XCTAssertEqual(entries1.map(\.name), ["Movies", "test.mkv"])
        XCTAssertEqual(entries1[0].path, "/media/Movies")
        XCTAssertEqual(entries1[1].size, 999)

        // Fallback from EPSV->PASV and MLSD->LIST.
        let listData = Data("drwxr-xr-x 2 u g 0 Jan 01 00:00 Docs\n-rw-r--r-- 1 u g 555 Jan 01 00:00 a.mp4\n".utf8)
        let mockFallback = MockFtpTransport(dataPayload: listData) { cmd in
            switch cmd {
            case "USER anonymous": return FtpReply(code: 230, message: "230 OK")
            case "OPTS UTF8 ON": return FtpReply(code: 502, message: "502 Not impl")
            case "TYPE I": return FtpReply(code: 200, message: "200 OK")
            case "EPSV": return FtpReply(code: 502, message: "502 No EPSV")
            case "PASV": return FtpReply(code: 227, message: "227 (127,0,0,1,156,65)")
            case "MLSD": return FtpReply(code: 500, message: "500 No MLSD")
            case "LIST": return FtpReply(code: 150, message: "150 Opening")
            case "QUIT": return FtpReply(code: 221, message: "221 Bye")
            default: return FtpReply(code: 500, message: "500 \(cmd)")
            }
        }
        let s2 = FtpSource(
            config: SourceConfig(id: "f2", kind: .ftp, name: "F2", address: "127.0.0.1"),
            transportFactory: { _, _ in mockFallback }
        )
        let entries2 = try await s2.list("")
        XCTAssertEqual(entries2.map(\.name), ["Docs", "a.mp4"])
        XCTAssertEqual(entries2[1].size, 555)
    }

    func testWebDavDoesNotDoubleDecodeLiteralPercent20AndIgnoresNestedHref() async throws {
        // Directory literally named "dir%20one" -> wire percent-encoded "dir%2520one" -> URL.path is "/dav/dir%20one".
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/dav/dir%2520one/</D:href>
            <D:propstat>
              <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/dir%2520one/movie.mkv</D:href>
            <D:propstat>
              <D:prop>
                <D:resourcetype/>
                <D:getcontentlength>2048</D:getcontentlength>
                <D:lockdiscovery>
                  <D:activelock>
                    <D:owner><D:href>http://evil.example/wrong-path</D:href></D:owner>
                  </D:activelock>
                </D:lockdiscovery>
              </D:prop>
            </D:propstat>
          </D:response>
        </D:multistatus>
        """
        let transport = MockHTTPTransport { _ in
            HTTPResponse(statusCode: 207, body: Data(xml.utf8))
        }
        let source = WebDavSource(
            config: SourceConfig(id: "w-pct", kind: .webdav, name: "DAV", address: "https://nas.local/dav"),
            transport: transport
        )
        let entries = try await source.list("/dir%2520one")
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].path, "/dav/dir%20one/movie.mkv")
        XCTAssertEqual(entries[0].name, "movie.mkv")
        XCTAssertEqual(entries[0].size, 2048)

        // Direct check: requestedPathIsDecoded=true preserves literal %20 when filtering self.
        let direct = WebDavSource.parseMultiStatusXML(
            Data(xml.utf8),
            requestedPath: "/dav/dir%20one",
            requestedPathIsDecoded: true
        )
        XCTAssertEqual(direct.count, 1)
        XCTAssertEqual(direct[0].path, "/dav/dir%20one/movie.mkv")
    }

    func testTcpFtpTransportReadDataChannelCancelsImmediately() async throws {
        // Bind a local TCP socket that accepts one connection and never sends data.
        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        var reuse: Int32 = 1
        _ = Darwin.setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(listenFD, 4), 0)

        var assigned = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &assigned) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(listenFD, $0, &len)
            }
        }
        let port = Int(UInt16(bigEndian: assigned.sin_port))
        defer { Darwin.close(listenFD) }

        let transport = TcpFtpTransport(host: "127.0.0.1", port: port)
        let started = Date()
        let readTask = Task {
            try await transport.readDataChannel(host: "127.0.0.1", port: port)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        readTask.cancel()

        do {
            _ = try await readTask.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected fast cancellation.
        } catch {
            // Any connection-cancelled error from NWConnection is also acceptable.
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(elapsed, 2.0, "readDataChannel should abort quickly when cancelled")
    }
}
