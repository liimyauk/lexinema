import XCTest
import LexinemaCore
import LexinemaDatabase
@testable import LexinemaSources

final class ExtendedCoverageTests: XCTestCase {
    // MARK: - HTTP & Retry & Probe edge cases

    func testHTTPResponseHeaderLookupIsCaseInsensitive() {
        let res = HTTPResponse(statusCode: 200, headers: ["X-Custom-Header": "abc", "Content-Type": "text/plain"], body: Data("hi".utf8))
        XCTAssertEqual(res.header("x-custom-header"), "abc")
        XCTAssertEqual(res.header("CONTENT-TYPE"), "text/plain")
        XCTAssertNil(res.header("missing"))
        XCTAssertEqual(res.bodyString, "hi")
    }

    func testHTTPRequestToURLRequestCopiesMethodHeadersBodyTimeout() {
        let req = HTTPRequest(
            method: "propfind",
            url: URL(string: "https://example.com/dav")!,
            headers: ["Depth": "1"],
            body: Data("xml".utf8),
            timeout: 7.5
        )
        let urlReq = req.toURLRequest()
        XCTAssertEqual(urlReq.httpMethod, "PROPFIND")
        XCTAssertEqual(urlReq.value(forHTTPHeaderField: "Depth"), "1")
        XCTAssertEqual(urlReq.httpBody, Data("xml".utf8))
        XCTAssertEqual(urlReq.timeoutInterval, 7.5)
    }

    func testStaleConnectionRetryDoesNotRetryNonStaleErrors() async {
        let counter = TestCounter()
        let retry = StaleConnectionRetryHTTPClient(transportFactory: {
            MockHTTPTransport { _ in
                await counter.inc()
                throw URLError(.cannotFindHost)
            }
        }, maxAttempts: 3)
        do {
            _ = try await retry.get(URL(string: "http://no-such-host")!)
            XCTFail("Expected error")
        } catch {}
        let attempts = await counter.value
        let retries = await retry.retryCount
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(retries, 0)
    }

    func testStaleConnectionRetryStopsAtMaxAttempts() async {
        let counter = TestCounter()
        let retry = StaleConnectionRetryHTTPClient(transportFactory: {
            MockHTTPTransport { _ in
                await counter.inc()
                throw SourceUnreachableError(detail: "broken pipe")
            }
        }, maxAttempts: 2)
        do {
            _ = try await retry.get(URL(string: "http://srv")!)
            XCTFail("Expected error")
        } catch {}
        let attempts = await counter.value
        let retries = await retry.retryCount
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(retries, 1)
    }

    func testStaleConnectionRetryRetriesURLErrorNetworkConnectionLost() async throws {
        let counter = TestCounter()
        let retry = StaleConnectionRetryHTTPClient(transportFactory: {
            MockHTTPTransport { _ in
                let n = await counter.inc()
                if n == 1 { throw URLError(.networkConnectionLost) }
                return HTTPResponse(statusCode: 200)
            }
        }, maxAttempts: 3)
        let res = try await retry.get(URL(string: "http://srv")!)
        XCTAssertEqual(res.statusCode, 200)
        let retries = await retry.retryCount
        XCTAssertEqual(retries, 1)
    }

    func testDescribeNetworkErrorFormatsKnownTypes() {
        XCTAssertEqual(describeNetworkError(SourceUnreachableError(detail: "x")), SourceUnreachableError.message)
        XCTAssertEqual(describeNetworkError(URLError(.timedOut)), SourceUnreachableError.message)
        XCTAssertTrue(describeNetworkError(WebDavError("boom")).contains("boom"))
    }

    func testMediaServerClientsWithoutLoggingOmitsLogLines() async throws {
        let (log, logDir) = try makeTempLog()
        defer { try? FileManager.default.removeItem(at: logDir) }
        let clients = MediaServerClients(log: log)
        let client = clients.create(
            subsystem: "lexinema.learning",
            transportFactory: { MockHTTPTransport { _ in HTTPResponse(statusCode: 200) } },
            logged: false
        )
        let res = try await client.get(URL(string: "http://dict.local/lookup")!)
        XCTAssertEqual(res.statusCode, 200)
        XCTAssertTrue(readAllLogText(in: logDir).isEmpty)
    }

    func testServerAddressProbeReturnsNilWhenAllFail() async {
        let transport = MockHTTPTransport { _ in HTTPResponse(statusCode: 500) }
        let result = await probeServerAddresses(["http://a:1", "http://b:2"], transport: transport)
        XCTAssertNil(result)
        let concurrent = await probeServerAddressesConcurrently(["http://a:1", "http://b:2"], transport: transport)
        XCTAssertNil(concurrent)
        let empty = await probeServerAddressesConcurrently([], transport: transport)
        XCTAssertNil(empty)
    }

    func testNormalizeServerBaseEdgeCases() {
        XCTAssertEqual(normalizeServerBase(""), "")
        XCTAssertEqual(normalizeServerBase("   "), "")
        XCTAssertEqual(normalizeServerBase("10.0.0.1:8096///"), "http://10.0.0.1:8096")
        XCTAssertEqual(normalizeServerBase("https://media.example.com/jf/"), "https://media.example.com/jf")
    }

    func testServerAddressProbeConcurrentPreservesPriorityOrder() async {
        let transport = MockHTTPTransport { req in
            if req.url.host == "first.local" {
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            return HTTPResponse(statusCode: 200)
        }
        let chosen = await probeServerAddressesConcurrently(
            ["http://first.local:8096", "http://second.local:8096"],
            transport: transport
        )
        XCTAssertEqual(chosen, "http://first.local:8096")
    }

    // MARK: - WebDAV & FTP edge cases

    func testWebDavHandlesAbsoluteHrefAndMalformedXML() {
        let xml = """
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>https://nas.local/dav/shows/ep01.mkv</D:href>
            <D:propstat><D:prop><D:getcontentlength>1024</D:getcontentlength></D:prop></D:propstat>
          </D:response>
        </D:multistatus>
        """
        let entries = WebDavSource.parseMultiStatusXML(Data(xml.utf8), requestedPath: "/dav/shows")
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "ep01.mkv")
        XCTAssertEqual(entries[0].size, 1024)

        let bad = WebDavSource.parseMultiStatusXML(Data("<not-xml".utf8))
        XCTAssertTrue(bad.isEmpty)
    }

    func testWebDavNoAuthHeaderWhenCredentialsEmpty() async throws {
        let source = WebDavSource(
            config: SourceConfig(id: "w", kind: .webdav, name: "DAV", address: "http://dav.local/media"),
            transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 207) }
        )
        let target = try await source.openEntry(RemoteEntry(path: "/clip.mp4", name: "clip.mp4", isDir: false))
        XCTAssertEqual(target.url, "http://dav.local/media/clip.mp4")
        XCTAssertTrue(target.headers.isEmpty)
    }

    func testWebDavMergedURLDeduplicatesRootAndHandlesNestedPaths() {
        let base = URL(string: "https://host.local/a/b")!
        XCTAssertEqual(WebDavSource.mergedURL(base: base, entryPath: "/a/b/c/d.mkv").absoluteString, "https://host.local/a/b/c/d.mkv")
        XCTAssertEqual(WebDavSource.mergedURL(base: base, entryPath: "/c/d.mkv").absoluteString, "https://host.local/a/b/c/d.mkv")
        XCTAssertEqual(WebDavSource.mergedURL(base: base, entryPath: "/").absoluteString, "https://host.local/a/b")
    }

    func testFtpRejectsBadGreetingAndBadPassword() async {
        let badGreet = MockFtpTransport(greeting: FtpReply(code: 421, message: "421 Busy")) { _ in
            FtpReply(code: 200, message: "OK")
        }
        let s1 = FtpSource(
            config: SourceConfig(id: "f1", kind: .ftp, name: "F", address: "h"),
            transportFactory: { _, _ in badGreet }
        )
        do {
            _ = try await s1.list("")
            XCTFail("Expected FtpError")
        } catch let err as FtpError {
            XCTAssertEqual(err.code, 421)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let badPass = MockFtpTransport { cmd in
            if cmd.hasPrefix("USER") { return FtpReply(code: 331, message: "331 Pass") }
            return FtpReply(code: 530, message: "530 Login incorrect")
        }
        let s2 = FtpSource(
            config: SourceConfig(id: "f2", kind: .ftp, name: "F", address: "h", username: "u", password: "bad"),
            transportFactory: { _, _ in badPass }
        )
        do {
            _ = try await s2.list("")
            XCTFail("Expected FtpError")
        } catch let err as FtpError {
            XCTAssertEqual(err.code, 530)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testFtpListIgnoresTotalAndBlankLinesAndSkipsDots() {
        let raw = """
        total 0
        
        drwxr-xr-x 2 u g 4096 Jan 01 10:00 .
        drwxr-xr-x 2 u g 4096 Jan 01 10:00 ..
        -rw-r--r-- 1 u g 42 Jan 01 10:00 single.mp4
        """
        let entries = FtpSource.parseList(raw)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "single.mp4")
        XCTAssertEqual(entries[0].size, 42)
    }

    // MARK: - FileBridge edge cases

    func testFileBridgeCloseAllClosesEveryReader() async throws {
        let bridge = FileBridge()
        let r1 = MemoryRemoteFileReader(data: Data([1, 2, 3]))
        let r2 = MemoryRemoteFileReader(data: Data([4, 5, 6]))
        _ = await bridge.register(r1)
        _ = await bridge.register(r2)
        let before = await bridge.entryCount
        XCTAssertEqual(before, 2)
        await bridge.closeAll()
        let after = await bridge.entryCount
        let c1 = await r1.closed
        let c2 = await r2.closed
        XCTAssertEqual(after, 0)
        XCTAssertTrue(c1)
        XCTAssertTrue(c2)
    }

    func testFileBridgeClampsEndBeyondEOF() async throws {
        let bridge = FileBridge()
        let data = Data("ABCDEFGH".utf8)
        let route = await bridge.register(MemoryRemoteFileReader(data: data))
        let token = String(route.dropFirst("/bridge/".count))
        let res = try await bridge.handle(token: token, method: "GET", rangeHeader: "bytes=4-999")
        XCTAssertEqual(res.statusCode, 206)
        XCTAssertEqual(res.headers["Content-Range"], "bytes 4-7/8")
        let body = try await res.readAll()
        XCTAssertEqual(String(data: body, encoding: .utf8), "EFGH")
    }

    func testFileBridgeSuffixLargerThanFileReturnsWholeFile() async throws {
        let bridge = FileBridge()
        let data = Data("HELLO".utf8)
        let route = await bridge.register(MemoryRemoteFileReader(data: data))
        let token = String(route.dropFirst("/bridge/".count))
        let res = try await bridge.handle(token: token, method: "GET", rangeHeader: "bytes=-999")
        XCTAssertEqual(res.statusCode, 206)
        XCTAssertEqual(res.headers["Content-Range"], "bytes 0-4/5")
        let body = try await res.readAll()
        XCTAssertEqual(body, data)
    }

    func testHTTPRangeReaderThrowsOnMissingContentLengthOrErrorStatus() async {
        let noLen = HTTPRangeFileReader(
            url: URL(string: "http://h/file")!,
            transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200) }
        )
        do {
            _ = try await noLen.length()
            XCTFail("Expected FileBridgeError")
        } catch {}

        let errRead = HTTPRangeFileReader(
            url: URL(string: "http://h/file")!,
            transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 500) }
        )
        do {
            _ = try await errRead.read(offset: 0, length: 10)
            XCTFail("Expected FileBridgeError")
        } catch {}
    }

    // MARK: - SMB edge cases

    func testSmb2StatusDescriptionsAndFileIdEncoding() {
        XCTAssertEqual(Smb2Status.describe(Smb2Status.success), "SUCCESS")
        XCTAssertEqual(Smb2Status.describe(Smb2Status.logonFailure), "STATUS_LOGON_FAILURE")
        XCTAssertEqual(Smb2Status.describe(Smb2Status.noMoreFiles), "STATUS_NO_MORE_FILES")
        XCTAssertEqual(Smb2Status.describe(0x1234_5678), "0x12345678")

        let fid = Smb2FileId(persistent: 1, volatile: 2)
        XCTAssertEqual(fid.encode().count, 16)
    }

    func testSmb2ParseShortBuffersThrowSmbException() {
        XCTAssertThrowsError(try Smb2Header.parse([1, 2, 3]))
        XCTAssertThrowsError(try Smb2Header.parse([UInt8](repeating: 0, count: 64)))
        XCTAssertThrowsError(try Smb2Messages.parseNegotiate([1, 2]))
        XCTAssertThrowsError(try Smb2Messages.parseTreeConnect([1, 2]))
        XCTAssertThrowsError(try Smb2Messages.parseCreate([1, 2]))
        XCTAssertThrowsError(try Smb2Messages.parseRead([1, 2]))
    }

    func testNtlmParseType2RejectsInvalidSignatureAndWrongType() {
        XCTAssertThrowsError(try NtlmAuth.parseType2([0, 1, 2]))
        var wrongType = NtlmAuth.signature + NtlmAuth.le32(1)
        wrongType.append(contentsOf: [UInt8](repeating: 0, count: 32))
        XCTAssertThrowsError(try NtlmAuth.parseType2(wrongType))
    }

    func testSmbSourceOpenEntryRequiresBridge() async {
        let source = SmbSource(config: SourceConfig(id: "s", kind: .smb, name: "SMB", address: "10.0.0.1"))
        do {
            _ = try await source.openEntry(RemoteEntry(path: "a.mkv", name: "a.mkv", isDir: false))
            XCTFail("Expected SmbException")
        } catch let err as SmbException {
            XCTAssertTrue(err.message.contains("FileBridgeServer"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testSmb21SigningUsesHMACSHA256() async throws {
        let t = MemorySmbTransport { req in
            let h = try Smb2Header.parse(req)
            if h.command == Smb2Command.negotiate {
                var w = Smb2Writer()
                w.u16(65); w.u16(3); w.u16(SmbDialect.smb210); w.u16(0)
                w.zeros(16); w.u32(0); w.u32(65536); w.u32(65536); w.u32(65536)
                w.zeros(16); w.u16(128); w.u16(0); w.u32(0)
                return Smb2Header(command: Smb2Command.negotiate, flags: Smb2Header.flagServerToRedir, messageId: h.messageId).encode() + w.bytes
            }
            if h.command == Smb2Command.sessionSetup && h.sessionId == 0 {
                let dom = utf16LEBytes("D")
                var t2 = NtlmAuth.signature + NtlmAuth.le32(2)
                t2 += NtlmAuth.le16(UInt16(dom.count)) + NtlmAuth.le16(UInt16(dom.count)) + NtlmAuth.le32(48)
                t2 += NtlmAuth.le32(NtlmAuth.flagUnicode | NtlmAuth.flagNtlm)
                t2 += unhex("0102030405060708") + [UInt8](repeating: 0, count: 8)
                t2 += NtlmAuth.le16(0) + NtlmAuth.le16(0) + NtlmAuth.le32(UInt32(48 + dom.count))
                t2 += dom
                var w = Smb2Writer()
                w.u16(9); w.u16(0); w.u16(72); w.u16(UInt16(t2.count)); w.append(t2)
                return Smb2Header(command: Smb2Command.sessionSetup, status: Smb2Status.moreProcessingRequired, flags: Smb2Header.flagServerToRedir, messageId: h.messageId, sessionId: 5).encode() + w.bytes
            }
            if h.command == Smb2Command.sessionSetup {
                var w = Smb2Writer(); w.u16(9); w.u16(0); w.u16(72); w.u16(0)
                return Smb2Header(command: Smb2Command.sessionSetup, flags: Smb2Header.flagServerToRedir, messageId: h.messageId, sessionId: 5).encode() + w.bytes
            }
            var w = Smb2Writer(); w.u16(16); w.u8(1); w.u8(0); w.u32(0); w.u32(0); w.u32(0)
            return Smb2Header(command: h.command, flags: Smb2Header.flagServerToRedir, messageId: h.messageId, treeId: 9, sessionId: 5).encode() + w.bytes
        }
        let client = SmbClient(transport: t, host: "h", share: "s", username: "u", password: "p")
        try await client.connect()
        let isSigned = await client.isSigned
        let neg = await client.negotiate
        XCTAssertTrue(isSigned)
        XCTAssertEqual(neg?.dialect, SmbDialect.smb210)
    }

    // MARK: - NFS edge cases

    func testNfsAttributesMtimeAndTypeFlags() {
        let dirAttrs = NfsAttributes(
            type: NfsFileType.directory, mode: 0o755, nlink: 2, uid: 0, gid: 0,
            size: 4096, used: 4096, rdevMajor: 0, rdevMinor: 0, fsid: 1, fileId: 1,
            atimeSeconds: 0, atimeNanos: 0, mtimeSeconds: 1_700_000_000, mtimeNanos: 500_000_000,
            ctimeSeconds: 0, ctimeNanos: 0
        )
        XCTAssertTrue(dirAttrs.isDirectory)
        XCTAssertFalse(dirAttrs.isRegular)
        XCTAssertEqual(dirAttrs.mtime.timeIntervalSince1970, 1_700_000_000.5, accuracy: 0.001)
    }

    func testNfsClientRequiresMountRpcAndThrowsOnErrorStatus() async {
        let t = MemoryRpcTransport { req in
            var r = XdrReader(req)
            let xid = try r.u32()
            var w = XdrWriter()
            w.u32(xid); w.u32(1); w.u32(0); w.u32(0); w.opaque([]); w.u32(0)
            w.u32(2) // NFS3ERR_NOENT
            return w.bytes
        }
        let client = NfsClient(nfsRpc: OncRpcClient(transport: t, authFlavor: .none, xidSeed: 1), mountRpc: nil)
        do {
            _ = try await client.mount("/")
            XCTFail("Expected NfsException")
        } catch {}

        do {
            _ = try await client.getattr(NfsFileHandle([1, 2, 3, 4]))
            XCTFail("Expected NfsException")
        } catch let err as NfsException {
            XCTAssertEqual(err.status, 2)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testNfsSourceHostAndPortParsing() {
        let s1 = NfsSource(config: SourceConfig(id: "n1", kind: .nfs, name: "N", address: "10.0.0.9:2049", extra: ["export": "/movies"]))
        XCTAssertEqual(s1.host, "10.0.0.9")
        XCTAssertEqual(s1.rpcbindPort, 2049)
        XCTAssertEqual(s1.exportPath, "/movies")

        let s2 = NfsSource(config: SourceConfig(id: "n2", kind: .nfs, name: "N", address: "nas.local"))
        XCTAssertEqual(s2.host, "nas.local")
        XCTAssertEqual(s2.rpcbindPort, 111)
        XCTAssertEqual(s2.exportPath, "/")
    }

    // MARK: - Jellyfin / Emby edge cases

    func testJellyfinAutoReloginOnExpiredToken() async throws {
        let counter = TestCounter()
        let transport = MockHTTPTransport { req in
            if req.url.path == "/Users/AuthenticateByName" {
                return jsonResponse(["AccessToken": "fresh-tok", "User": ["Id": "u1", "Name": "Alice"]])
            }
            if req.url.path == "/Users/Me" {
                let n = await counter.inc()
                if n == 1 { return HTTPResponse(statusCode: 401) }
                XCTAssertEqual(req.headers["X-Emby-Token"], "fresh-tok")
                return jsonResponse(["Id": "u1", "Name": "Alice"])
            }
            return HTTPResponse(statusCode: 404)
        }
        let source = JellyfinEmbySource(
            config: SourceConfig(
                id: "jf-relogin",
                kind: .jellyfin,
                name: "JF",
                address: "http://jf.local",
                username: "alice",
                password: "pw",
                extra: ["accessToken": "old-tok", "userId": "u1"]
            ),
            transport: transport
        )
        let user = try await source.currentUser()
        XCTAssertEqual(user.name, "Alice")
        let session = await source.currentSession()
        XCTAssertEqual(session?.accessToken, "fresh-tok")
    }

    func testJellyfinFiltersWithFallbackAndCatalogPageAndEpisodesSort() async throws {
        let transport = MockHTTPTransport { req in
            switch req.url.path {
            case "/Items/Filters":
                return HTTPResponse(statusCode: 404)
            case "/Users/u1/Items":
                let q = req.url.query ?? ""
                if q.contains("IncludeItemTypes=Episode") {
                    return jsonResponse(["Items": [
                        ["Id": "e2", "Name": "Ep2", "Type": "Episode", "ParentIndexNumber": 1, "IndexNumber": 2],
                        ["Id": "e1", "Name": "Ep1", "Type": "Episode", "ParentIndexNumber": 1, "IndexNumber": 1],
                        ["Id": "e3", "Name": "S2E1", "Type": "Episode", "ParentIndexNumber": 2, "IndexNumber": 1],
                    ]])
                }
                return jsonResponse([
                    "TotalRecordCount": 5,
                    "Items": [
                        ["Id": "m1", "Name": "A", "Type": "Movie", "ProductionYear": 2022, "Genres": ["Action"], "OfficialRating": "PG-13"],
                        ["Id": "m2", "Name": "B", "Type": "Movie", "ProductionYear": 2024, "Genres": ["Sci-Fi", "Action"], "OfficialRating": "R"],
                    ],
                ])
            default:
                return HTTPResponse(statusCode: 404)
            }
        }
        let source = JellyfinEmbySource(
            config: SourceConfig(id: "jf2", kind: .jellyfin, name: "JF", address: "http://jf", extra: ["accessToken": "t", "userId": "u1"]),
            transport: transport
        )
        let filters = try await source.filtersWithFallback(parentId: "v1")
        XCTAssertEqual(filters.genres, ["Action", "Sci-Fi"])
        XCTAssertEqual(filters.years, [2024, 2022])
        XCTAssertEqual(filters.officialRatings, ["PG-13", "R"])

        let page = try await source.catalogPage(parentId: "v1", query: CatalogQuery(genres: ["Action"], playState: .unplayed), startIndex: 0, limit: 2)
        XCTAssertEqual(page?.items.count, 2)
        XCTAssertEqual(page?.totalRecordCount, 5)
        XCTAssertTrue(page?.hasMore == true)

        let episodes = try await source.catalogEpisodes(parentId: "series1", recursive: true)
        XCTAssertEqual(episodes.map(\.id), ["e1", "e2", "e3"])
    }

    func testJellyfinResolveAddressFailoverAndAllUnreachable() async throws {
        let transport = MockHTTPTransport { req in
            if req.url.host == "backup.local" && req.url.path == "/System/Info/Public" {
                return jsonResponse(["ServerName": "Backup"])
            }
            return HTTPResponse(statusCode: 500)
        }
        let plan = encodePlexConnections(PlexConnectionPlan(candidates: ["http://primary.local:8096", "http://backup.local:8096"]))
        let source = JellyfinEmbySource(
            config: SourceConfig(id: "jf3", kind: .emby, name: "E", address: "http://primary.local:8096", extra: ["connectionsJson": plan]),
            transport: transport
        )
        try await source.resolveAddress()
        let base = await source.gateway.base
        XCTAssertEqual(base, "http://backup.local:8096")

        let allFail = JellyfinEmbySource(
            config: SourceConfig(id: "jf4", kind: .emby, name: "E", address: "http://dead1:8096", extra: ["connectionsJson": encodePlexConnections(PlexConnectionPlan(candidates: ["http://dead2:8096"]))]),
            transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 503) }
        )
        do {
            try await allFail.resolveAddress()
            XCTFail("Expected SourceUnreachableError")
        } catch {
            XCTAssertTrue(error is SourceUnreachableError)
        }
    }

    func testJellyfinURLBuilders() async {
        let gw = JellyfinApiGateway(baseUrl: "http://jf:8096", sourceId: "1")
        await gw.setSession(JellyfinSession(accessToken: "abc", userId: "u", userName: "n"))
        let poster = await gw.posterUrl(itemId: "i1", tag: "t1", maxWidth: 400)
        let backdrop = await gw.backdropUrl(itemId: "i1", tag: "b1")
        let logo = await gw.logoUrl(itemId: "i1", tag: "l1", maxWidth: 640)
        let nilPoster = await gw.posterUrl(itemId: "i1", tag: nil)
        let stream = await gw.streamUrl(itemId: "i1")
        let msStream = await gw.streamUrl(itemId: "i1", mediaSource: MediaSourceData(id: "ms2", name: "Alt"))
        let strmStream = await gw.streamUrl(itemId: "i1", mediaSource: MediaSourceData(id: "ms3", name: "STRM", path: "https://cdn/v.mkv"))

        XCTAssertEqual(poster, "http://jf:8096/Items/i1/Images/Primary?tag=t1&maxWidth=400")
        XCTAssertEqual(backdrop, "http://jf:8096/Items/i1/Images/Backdrop?tag=b1")
        XCTAssertEqual(logo, "http://jf:8096/Items/i1/Images/Logo?tag=l1&maxWidth=640")
        XCTAssertNil(nilPoster)
        XCTAssertEqual(stream, "http://jf:8096/Videos/i1/stream?static=true&api_key=abc")
        XCTAssertEqual(msStream, "http://jf:8096/Videos/i1/stream?static=true&MediaSourceId=ms2&api_key=abc")
        XCTAssertEqual(strmStream, "https://cdn/v.mkv")
    }

    func testJellyfinAuthExceptionMessagesMatchL10n() {
        XCTAssertEqual(JellyfinAuthException(method: "POST", path: "/x", statusCode: 401, expired: false).message, S.loginRejected)
        XCTAssertEqual(JellyfinAuthException(method: "GET", path: "/x", statusCode: 401, expired: true).message, S.loginExpired)
        XCTAssertEqual(JellyfinAuthException.needsReauthMessage, S.reloginRequired)
    }

    // MARK: - Plex edge cases

    func testPlexSourceDiscoversServerFromResourcesAndReportsAllUnreachable() async throws {
        let transport = MockHTTPTransport { req in
            if req.url.host == "plex.tv" && req.url.path == "/api/v2/resources" {
                return jsonResponse([[
                    "name": "MyPlex",
                    "clientIdentifier": "id1",
                    "provides": "server",
                    "accessToken": "srv-tok",
                    "connections": [["uri": "http://192.168.1.9:32400", "local": true]],
                ]])
            }
            if req.url.host == "192.168.1.9" && req.url.path == "/identity" {
                return jsonResponse(["MediaContainer": ["claimed": true]])
            }
            return HTTPResponse(statusCode: 500)
        }
        let s = PlexSource(
            config: SourceConfig(id: "p1", kind: .plex, name: "P", address: "", extra: ["token": "acct-tok"]),
            transport: transport
        )
        let resolved = try await s.serverBase()
        let activeTok = await s.currentToken
        let savedConns = await s.latestConnectionsJson
        XCTAssertEqual(resolved, "http://192.168.1.9:32400")
        XCTAssertEqual(activeTok, "srv-tok")
        XCTAssertNotNil(savedConns)

        let deadSource = PlexSource(
            config: SourceConfig(id: "p2", kind: .plex, name: "P2", address: "http://dead.plex:32400", extra: ["token": "t"]),
            transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 503) }
        )
        do {
            _ = try await deadSource.serverBase()
            XCTFail("Expected SourceUnreachableError")
        } catch {
            XCTAssertTrue(error is SourceUnreachableError)
        }
    }

    func testPlexApiClientSearchContinueWatchingRecentlyAddedAllLeavesSimilar() async throws {
        let transport = MockHTTPTransport { req in
            switch req.url.path {
            case "/hubs/continueWatching":
                return jsonResponse(["MediaContainer": ["Metadata": [["ratingKey": "cw1", "title": "CW"]]]])
            case "/library/recentlyAdded":
                return jsonResponse(["MediaContainer": ["Metadata": [["ratingKey": "ra1", "title": "RA"]]]])
            case "/library/metadata/s1/allLeaves":
                return jsonResponse(["MediaContainer": ["Metadata": [["ratingKey": "ep1", "title": "Ep1"]]]])
            case "/library/metadata/m1/similar":
                return jsonResponse(["MediaContainer": ["Metadata": [["ratingKey": "sim1", "title": "Sim"]]]])
            case "/search":
                return jsonResponse(["MediaContainer": ["Metadata": [["ratingKey": "sr1", "title": "Found"]]]])
            default:
                return HTTPResponse(statusCode: 404)
            }
        }
        let api = PlexApiClient(transport: transport)
        let cw = try await api.continueWatching(serverBase: "http://p:32400", token: "t")
        let ra = try await api.recentlyAdded(serverBase: "http://p:32400", token: "t")
        let leaves = try await api.allLeaves(serverBase: "http://p:32400", token: "t", ratingKey: "s1")
        let sim = try await api.similar(serverBase: "http://p:32400", token: "t", ratingKey: "m1")
        let found = try await api.search(serverBase: "http://p:32400", token: "t", queryText: "Found")

        XCTAssertEqual(cw.first?.ratingKey, "cw1")
        XCTAssertEqual(ra.first?.ratingKey, "ra1")
        XCTAssertEqual(leaves.first?.ratingKey, "ep1")
        XCTAssertEqual(sim.first?.ratingKey, "sim1")
        XCTAssertEqual(found.first?.ratingKey, "sr1")
        XCTAssertEqual(api.imageUrl(serverBase: "http://p:32400", path: "/thumb", token: "t"), "http://p:32400/thumb?X-Plex-Token=t")
        XCTAssertEqual(api.imageUrl(serverBase: "http://p:32400", path: "/thumb?w=100", token: "t"), "http://p:32400/thumb?w=100&X-Plex-Token=t")
        XCTAssertNil(api.imageUrl(serverBase: "http://p:32400", path: nil, token: "t"))
    }

    func testPlexAccountTokenResolverAndPinTimeout() async throws {
        let s = PlexSource(
            config: SourceConfig(id: "pa", kind: .plex, name: "P", address: "", extra: ["accountRef": "acct-1"]),
            transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 200) },
            accountTokenResolver: { $0 == "acct-1" ? "resolved-tok" : nil }
        )
        let hasTok = await s.hasToken
        let tok = await s.currentToken
        XCTAssertTrue(hasTok)
        XCTAssertEqual(tok, "resolved-tok")

        let pinService = PlexPinAuthService(
            client: PlexApiClient(transport: MockHTTPTransport { req in
                if req.method == "POST" { return jsonResponse(["id": 1, "code": "ZZZZ"]) }
                return jsonResponse(["id": 1, "code": "ZZZZ", "authToken": NSNull()])
            }),
            pollInterval: 0.005,
            timeout: 0.02
        )
        _ = try await pinService.begin()
        do {
            _ = try await pinService.waitForToken()
            XCTFail("Expected timeout")
        } catch let urlErr as URLError {
            XCTAssertEqual(urlErr.code, .timedOut)
        }
    }

    // MARK: - CatalogService extra coverage

    func testCatalogServiceSearchUncachedAndClear() async throws {
        let counter = TestCounter()
        let transport = MockHTTPTransport { req in
            await counter.inc()
            let q = req.url.query ?? ""
            if q.contains("SearchTerm=") {
                return jsonResponse(["Items": [["Id": "s1", "Name": "Hit", "Type": "Movie"]]])
            }
            return jsonResponse(["Items": [["Id": "v1", "Name": "Movies"]]])
        }
        let emby = JellyfinEmbySource(
            config: SourceConfig(id: "c1", kind: .emby, name: "E", address: "http://e", extra: ["accessToken": "t", "userId": "u1"]),
            transport: transport
        )
        let svc = RemoteMediaCatalogService(freshness: 300)
        _ = try await svc.search(for: emby, term: "Hit")
        _ = try await svc.search(for: emby, term: "Hit")
        let searchCalls = await counter.value
        XCTAssertEqual(searchCalls, 2)

        _ = try await svc.views(for: emby)
        _ = try await svc.views(for: emby)
        let afterCache = await counter.value
        XCTAssertEqual(afterCache, 3)

        await svc.clear()
        _ = try await svc.views(for: emby)
        let afterClear = await counter.value
        XCTAssertEqual(afterClear, 4)
    }

    func testMediaSegmentsLookupKeysNoSessionReturnsNil() async {
        let gw = JellyfinApiGateway(baseUrl: "http://jf", sourceId: "x")
        let keys = await MediaSegmentsProvider(gateway: gw).lookupKeys(itemId: "i")
        XCTAssertNil(keys)
    }

    func testMediaSegmentsModelProperties() {
        let intro = ServerMediaSegment(type: "Intro", startMs: 1000, endMs: 5000)
        let credits = ServerMediaSegment(type: "Credits", startMs: 10000, endMs: 15000)
        XCTAssertTrue(intro.isIntro)
        XCTAssertFalse(intro.isCredits)
        XCTAssertEqual(intro.durationMs, 4000)
        XCTAssertTrue(credits.isCredits)
        XCTAssertTrue(MediaSegmentLookupKeys(imdbId: "tt1").hasAnyId)
        XCTAssertFalse(MediaSegmentLookupKeys().hasAnyId)
    }

    func testJsonIntegerZeroAndOneNotConfusedWithBoolean() {
        let jf = JellyfinApiGateway.itemFromJson([
            "Id": "e1",
            "Name": "Ep",
            "Type": "Episode",
            "ParentIndexNumber": 1,
            "IndexNumber": 0,
            "ProductionYear": 1,
            "CommunityRating": 1.0,
        ])
        XCTAssertEqual(jf.parentIndexNumber, 1)
        XCTAssertEqual(jf.indexNumber, 0)
        XCTAssertEqual(jf.productionYear, 1)
        XCTAssertEqual(jf.communityRating, 1.0)

        let plex = PlexItem.fromJson([
            "ratingKey": "1",
            "title": "Ep",
            "parentIndex": 1,
            "index": 0,
            "viewCount": 1,
            "viewOffset": 0,
        ])
        XCTAssertEqual(plex.parentIndex, 1)
        XCTAssertEqual(plex.index, 0)
        XCTAssertEqual(plex.viewCount, 1)
        XCTAssertTrue(plex.isPlayed)
        XCTAssertFalse(plex.hasResume)
    }

    func testSmbFileReaderMultiChunkReadAndClose() async throws {
        let data = Array("0123456789ABCDEFGH".utf8)
        let transport = MemorySmbTransport { req in
            let h = try Smb2Header.parse(req)
            if h.command == Smb2Command.read {
                let reqLen = Int(UInt32(req[68]) | (UInt32(req[69]) << 8) | (UInt32(req[70]) << 16) | (UInt32(req[71]) << 24))
                var off: UInt64 = 0
                for i in 0..<8 { off |= UInt64(req[72 + i]) << (8 * i) }
                let s = min(Int(off), data.count)
                let e = min(s + reqLen, data.count)
                let slice = Array(data[s..<e])
                var w = Smb2Writer()
                w.u16(17); w.u8(80); w.u8(0); w.u32(UInt32(slice.count)); w.u32(UInt32(data.count - e)); w.u32(0)
                w.append(slice)
                return Smb2Header(command: Smb2Command.read, flags: Smb2Header.flagServerToRedir, messageId: h.messageId).encode() + w.bytes
            }
            return Smb2Header(command: h.command, flags: Smb2Header.flagServerToRedir, messageId: h.messageId).encode()
        }
        let client = SmbClient(transport: transport, host: "h", share: "s", username: "u", password: "p")
        let reader = SmbFileReader(client: client, fileId: Smb2FileId(persistent: 1, volatile: 2), size: Int64(data.count), chunkSize: 5)
        let readLen = try await reader.length()
        XCTAssertEqual(readLen, Int64(data.count))
        let out = try await reader.read(offset: 2, length: 12)
        XCTAssertEqual(String(data: out, encoding: .utf8), "23456789ABCD")
        await reader.close()
        let callCount = await transport.callCount
        XCTAssertEqual(callCount, 4) // 3 reads (5+5+2) + 1 close
    }

    func testNfsFileReaderLengthCachingAndEOF() async throws {
        let data = Array("HELLO_NFS".utf8)
        let transport = MemoryRpcTransport { req in
            var r = XdrReader(req)
            let xid = try r.u32()
            _ = try r.u32(); _ = try r.u32(); _ = try r.u32(); _ = try r.u32()
            let proc = try r.u32()
            _ = try r.u32(); _ = try r.opaque()
            _ = try r.u32(); _ = try r.opaque()

            var w = XdrWriter()
            w.u32(xid); w.u32(1); w.u32(0); w.u32(0); w.opaque([]); w.u32(0)
            w.u32(0) // NFS3_OK
            if proc == NfsClient.procGetattr {
                w.boolean(true); w.u32(1); w.u32(0o644); w.u32(1); w.u32(0); w.u32(0)
                w.u64(UInt64(data.count)); w.u64(UInt64(data.count))
                w.u32(0); w.u32(0); w.u64(1); w.u64(1)
                w.u32(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0); w.u32(0)
            } else {
                w.boolean(false)
                w.u32(UInt32(data.count))
                w.boolean(true) // eof
                w.opaque(data)
            }
            return w.bytes
        }
        let client = NfsClient(nfsRpc: OncRpcClient(transport: transport, authFlavor: .none, xidSeed: 1))
        let reader = NfsFileReader(client: client, handle: NfsFileHandle([1, 2, 3, 4]))
        let l1 = try await reader.length()
        let l2 = try await reader.length()
        XCTAssertEqual(l1, Int64(data.count))
        XCTAssertEqual(l2, Int64(data.count))
        let body = try await reader.read(offset: 0, length: 100)
        XCTAssertEqual(String(data: body, encoding: .utf8), "HELLO_NFS")
        let calls = await transport.callCount
        XCTAssertEqual(calls, 2) // 1 getattr (cached) + 1 read
    }

    func testJellyfinDiscoveryQueriesRandomCollectionsTopRatedRecentlyPlayed() async throws {
        let transport = MockHTTPTransport { req in
            let q = req.url.query ?? ""
            if q.contains("SortBy=Random") {
                return jsonResponse(["Items": [["Id": "rnd", "Name": "Random", "Type": "Movie"]]])
            }
            if q.contains("IncludeItemTypes=BoxSet") {
                return jsonResponse(["Items": [["Id": "box", "Name": "Trilogy", "Type": "BoxSet"]]])
            }
            if q.contains("SortBy=CommunityRating") {
                return jsonResponse(["Items": [["Id": "top", "Name": "Top", "Type": "Movie"]]])
            }
            if q.contains("SortBy=DatePlayed") {
                return jsonResponse(["Items": [["Id": "rec", "Name": "Recent", "Type": "Movie"]]])
            }
            return jsonResponse(["Items": []])
        }
        let source = JellyfinEmbySource(
            config: SourceConfig(id: "d1", kind: .jellyfin, name: "JF", address: "http://jf", extra: ["accessToken": "t", "userId": "u1"]),
            transport: transport
        )
        let rnd = try await source.randomItems(limit: 5)
        let col = try await source.collectionItems(limit: 5)
        let top = try await source.topRatedUnwatchedItems(limit: 5)
        let rec = try await source.recentlyPlayedItems(limit: 5)
        XCTAssertEqual(rnd.first?.id, "rnd")
        XCTAssertEqual(col.first?.id, "box")
        XCTAssertEqual(top.first?.id, "top")
        XCTAssertEqual(rec.first?.id, "rec")
    }

    func testPlexApiClientThrowsOnNon2xx() async {
        let api = PlexApiClient(transport: MockHTTPTransport { _ in HTTPResponse(statusCode: 401, body: Data("nope".utf8)) })
        do {
            _ = try await api.librarySections(serverBase: "http://p:32400", token: "bad")
            XCTFail("Expected PlexApiException")
        } catch let err as PlexApiException {
            XCTAssertEqual(err.statusCode, 401)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMediaServerRegistryNonAuthSourceDefaults() async {
        let registry = MediaServerRegistry()
        let local = LocalSource(config: SourceConfig(id: "loc", kind: .local, name: "Local", address: "/tmp"))
        await registry.register(sourceId: "loc", source: local)
        let isLogged = await registry.isLoggedIn(sourceId: "loc")
        let needs = await registry.needsReauth(sourceId: "loc")
        let auth = await registry.auth(for: "loc")
        XCTAssertFalse(isLogged)
        XCTAssertFalse(needs)
        XCTAssertNil(auth)
    }

    func testSourceConfigFromJsonPreservesNumericZeroAndOneVsBooleans() throws {
        let jsonData = Data(#"{"id":"n1","kind":"nfs","name":"NFS","address":"10.0.0.9","extra":{"uid":0,"gid":1,"flagTrue":true,"flagFalse":false,"label":"ok"}}"#.utf8)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: jsonData) as? [String: Any])
        let cfg = SourceConfig.fromJson(dict)
        XCTAssertEqual(cfg.extra["uid"], "0")
        XCTAssertEqual(cfg.extra["gid"], "1")
        XCTAssertEqual(cfg.extra["flagTrue"], "true")
        XCTAssertEqual(cfg.extra["flagFalse"], "false")
        XCTAssertEqual(cfg.extra["label"], "ok")

        let qData = Data(#"{"key":"k","title":"t","throughCache":1}"#.utf8)
        let qDict = try XCTUnwrap(JSONSerialization.jsonObject(with: qData) as? [String: Any])
        XCTAssertFalse(QueueItem.fromJson(qDict).throughCache)

        let qBoolData = Data(#"{"key":"k","title":"t","throughCache":true}"#.utf8)
        let qBoolDict = try XCTUnwrap(JSONSerialization.jsonObject(with: qBoolData) as? [String: Any])
        XCTAssertTrue(QueueItem.fromJson(qBoolDict).throughCache)

        let styleData = Data(#"{"originalSize":1,"translationSize":0,"backgroundOpacity":1}"#.utf8)
        let styleDict = try XCTUnwrap(JSONSerialization.jsonObject(with: styleData) as? [String: Any])
        let style = SubtitleStyle.fromJson(styleDict)
        XCTAssertEqual(style.originalSize, 1)
        XCTAssertEqual(style.translationSize, 0)
        XCTAssertEqual(style.backgroundOpacity, 1.0)

        let layout = HomeLayoutConfig.decode(#"{"mergeUpNext":0,"groupLatestByLibrary":false}"#)
        XCTAssertTrue(layout.mergeUpNext) // numeric 0 is not a JSON bool, falls back to default true
        XCTAssertFalse(layout.groupLatestByLibrary)
    }
}

private actor TestCounter {
    private(set) var value = 0
    @discardableResult
    func inc() -> Int {
        value += 1
        return value
    }
}
