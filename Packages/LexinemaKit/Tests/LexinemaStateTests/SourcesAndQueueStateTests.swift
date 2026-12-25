import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import LexinemaState
import Testing

@Suite("SourcesState & PlaybackQueueState Tests", .serialized)
@MainActor
struct SourcesAndQueueStateTests {
    private func makeSourcesState() async throws -> (SourcesState, SettingsModel, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexinema-src-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let db = try LexinemaDatabase.open(dir.appendingPathComponent("db.sqlite").path)
        let repo = SourcesRepository(db)
        let keychain = MemoryKeychainBackend()
        let secrets = SecureStore(backend: keychain)
        let prefs = MemoryPrefsBackend()
        let store = SettingsStore(backend: prefs, secrets: secrets)
        await store.load()
        let settings = SettingsModel(store: store, secrets: secrets, proxyService: ProxyService(systemReader: { ProxySettings() }))
        let registry = MediaServerRegistry()
        let catalog = RemoteMediaCatalogService()
        let bridge = FileBridgeServer()
        let state = SourcesState(
            repository: repo,
            secrets: secrets,
            settings: settings,
            registry: registry,
            catalogService: catalog,
            fileBridge: bridge,
            httpTransport: StubHTTPTransport()
        )
        return (state, settings, dir)
    }

    @Test("CRUD supports all 8 media source kinds using exact Flutter persistence contract")
    func supportsAllEightSourceKinds() async throws {
        let (state, settings, dir) = try await makeSourcesState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let kinds: [SourceKind] = [.local, .smb, .ftp, .webdav, .nfs, .emby, .jellyfin, .plex]
        var ids: [String] = []

        for kind in kinds {
            let draft = SourceConfig(
                id: "",
                kind: kind,
                name: "Test \(kind.rawValue)",
                address: kind == .local ? dir.path : "http://127.0.0.1:8096",
                username: "user-\(kind.rawValue)",
                password: "pw-\(kind.rawValue)",
                extra: ["share": "media"]
            )
            let saved = try await state.addSource(draft)
            #expect(!saved.id.isEmpty)
            #expect(state.sourceRowIds[saved.id] != nil)
            ids.append(saved.id)

            // Verify credential_ref is "source:<configId>" (not JSON)
            let rowId = state.sourceRowIds[saved.id]!
            let row = state.repository.byId(rowId)
            #expect(row?.credentialRef == "source:\(saved.id)")

            // Verify username & extra keys in SettingsStore
            #expect(settings.store.raw("source.credentials.\(saved.id)") as? String == "user-\(kind.rawValue)")
            #expect(settings.store.raw("source.session.\(saved.id)") as? String != nil)

            // Local sources skip Keychain password storage
            if kind == .local {
                #expect(await state.readSecret(for: saved.id) == nil)
            } else {
                #expect(await state.readSecret(for: saved.id) == "pw-\(kind.rawValue)")
                #expect(await state.secrets.read("source:\(saved.id):password") == "pw-\(kind.rawValue)")
            }
        }

        #expect(state.sources.count == 8)
        #expect(state.serverSources.count == 3)
        #expect(state.fileSources.count == 5)

        // Edit one source
        var edited = state.sources.first(where: { $0.kind == .emby })!
        edited.name = "Renamed Emby"
        edited.password = "new-token"
        edited.extra["userId"] = "uid-42"
        edited.extra["connectionsJson"] = "[\"http://lan:8096\"]"
        _ = try await state.updateSource(edited)
        #expect(state.sources.first(where: { $0.id == edited.id })?.name == "Renamed Emby")
        #expect(await state.readSecret(for: edited.id) == "new-token")
        let editedRow = state.repository.byId(state.sourceRowIds[edited.id]!)
        #expect(editedRow?.remoteUserId == "uid-42")
        #expect(editedRow?.connectionsJson == "[\"http://lan:8096\"]")

        // Delete one source clears DB row, Keychain, credentials, and session keys
        let removedId = edited.id
        await state.deleteSource(id: removedId)
        #expect(state.sources.count == 7)
        #expect(state.sourceRowIds[removedId] == nil)
        #expect(await state.readSecret(for: removedId) == nil)
        #expect(settings.store.raw("source.credentials.\(removedId)") == nil)
        #expect(settings.store.raw("source.session.\(removedId)") == nil)
        #expect(state.serverSources.count == 2)

        // Plex account token contract (source.account.<accountRef>)
        await state.writeAccountToken("plex-acct-1", token: "tok-xyz")
        #expect(state.readAccountToken("plex-acct-1") == "tok-xyz")
        #expect(settings.store.raw("source.account.plex-acct-1") as? String == "tok-xyz")
        await state.deleteAccountToken("plex-acct-1")
        #expect(state.readAccountToken("plex-acct-1") == nil)

        // Reload from DB preserves remaining 7 sources + secrets
        await state.load()
        #expect(state.sources.count == 7)
        let jelly = state.sources.first(where: { $0.kind == .jellyfin })
        #expect(jelly?.username == "user-jellyfin")
        #expect(jelly?.password == "pw-jellyfin")
    }

    @Test("legacy Flutter database rows, prefs, Keychain secrets, and orphan rows load intact")
    func legacyMigrationCompatibility() async throws {
        let (state, settings, dir) = try await makeSourcesState()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Seed an original-format Emby row (credential_ref = "source:emby-1", remote_user_id missing, connections_json set)
        let embyRowId = state.repository.insert(SourceRow(
            type: "emby",
            name: "Legacy Emby",
            baseUrl: "http://emby.local:8096",
            credentialRef: "source:emby-1",
            remoteUserId: nil,
            connectionsJson: "[\"http://emby.wan:8096\"]"
        ))
        await settings.store.setValue("source.credentials.emby-1", "alice")
        await settings.store.setValue("source.session.emby-1", "{\"accessToken\":\"tok-abc\",\"userId\":\"u-99\"}")
        try await state.secrets.write("source:emby-1:password", "legacy-pass")

        // Seed an orphan row with no credential_ref
        let orphanRowId = state.repository.insert(SourceRow(
            type: "local",
            name: "Orphan Folder",
            localPath: dir.path,
            credentialRef: nil
        ))

        await state.load()
        #expect(state.sources.count == 2)

        let emby = state.sources.first(where: { $0.id == "emby-1" })
        #expect(emby != nil)
        #expect(emby?.name == "Legacy Emby")
        #expect(emby?.username == "alice")
        #expect(emby?.password == "legacy-pass")
        #expect(emby?.extra["accessToken"] == "tok-abc")
        #expect(emby?.extra["userId"] == "u-99")
        #expect(emby?.extra["connectionsJson"] == "[\"http://emby.wan:8096\"]")
        #expect(state.sourceRowIds["emby-1"] == embyRowId)
        // remote_user_id column was backfilled from legacy session extra
        #expect(state.repository.byId(embyRowId)?.remoteUserId == "u-99")

        // Orphan row was claimed as "src-<rowId>" and credential_ref patched
        let claimedId = "src-\(orphanRowId)"
        let orphan = state.sources.first(where: { $0.id == claimedId })
        #expect(orphan?.name == "Orphan Folder")
        #expect(orphan?.address == dir.path)
        #expect(state.sourceRowIds[claimedId] == orphanRowId)
        #expect(state.repository.byId(orphanRowId)?.credentialRef == "source:\(claimedId)")
    }

    @Test("sidebar hidden filtering excludes hidden sources without deleting them")
    func sidebarHiddenFiltering() async throws {
        let (state, settings, dir) = try await makeSourcesState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let emby = try await state.addSource(SourceConfig(id: "", kind: .emby, name: "Emby", address: "http://a"))
        let local = try await state.addSource(SourceConfig(id: "", kind: .local, name: "Local", address: dir.path))

        #expect(state.visibleServerSources.count == 1)
        #expect(state.visibleFileSources.count == 1)

        settings.setSourceVisibleInSidebar(emby.id, isServer: true, visible: false)
        settings.setSourceVisibleInSidebar(local.id, isServer: false, visible: false)
        await settings.flushPendingWrites()

        #expect(settings.store.raw("server-sidebar-visible-\(emby.id)") as? Bool == false)
        #expect(settings.store.raw("file-source-sidebar-visible-\(local.id)") as? Bool == false)
        #expect(state.serverSources.count == 1)
        #expect(state.visibleServerSources.isEmpty)
        #expect(state.fileSources.count == 1)
        #expect(state.visibleFileSources.isEmpty)
    }

    @Test("markNeedsReauth and local testConnection update online status map")
    func reauthAndLocalConnectionTest() async throws {
        let (state, _, dir) = try await makeSourcesState()
        defer { try? FileManager.default.removeItem(at: dir) }

        let validLocal = try await state.addSource(SourceConfig(id: "", kind: .local, name: "OK", address: dir.path))
        let missingLocal = try await state.addSource(SourceConfig(id: "", kind: .local, name: "Bad", address: dir.path + "/missing"))

        let okResult = await state.testConnection(for: validLocal)
        #expect(okResult.success)
        #expect(state.onlineStatus[validLocal.id] == true)

        let failResult = await state.testConnection(for: missingLocal)
        #expect(!failResult.success)
        #expect(state.onlineStatus[missingLocal.id] == false)
        #expect(state.errorMap[missingLocal.id] != nil)

        state.markNeedsReauth(validLocal.id, true)
        #expect(state.needsReauthIds.contains(validLocal.id))
        #expect(state.onlineStatus[validLocal.id] == false)
    }

    @Test("PlaybackQueueState play, next, previous, jump, remove, and playToken increment")
    func playbackQueueOperations() async throws {
        let host = RecordingWindowHost()
        let queue = PlaybackQueueState(windowHost: host)

        #expect(queue.currentItem == nil)
        #expect(!queue.hasNext)
        #expect(!queue.hasPrevious)
        #expect(queue.playToken == 0)

        let items = [
            QueueItem(key: "k1", title: "Ep 1", target: StreamTarget(localPath: "/a.mp4")),
            QueueItem(key: "k2", title: "Ep 2", target: StreamTarget(localPath: "/b.mp4")),
            QueueItem(key: "k3", title: "Ep 3", target: StreamTarget(localPath: "/c.mp4")),
        ]

        queue.play(items: items, startIndex: 0, openWindow: true)
        try await Task.sleep(nanoseconds: 30_000_000)

        #expect(queue.playToken == 1)
        #expect(queue.currentIndex == 0)
        #expect(queue.currentItem?.title == "Ep 1")
        #expect(queue.hasNext)
        #expect(!queue.hasPrevious)
        #expect(host.calls == ["openPlayer"])

        let n1 = queue.next()
        #expect(n1?.title == "Ep 2")
        #expect(queue.playToken == 2)
        #expect(queue.hasPrevious)
        #expect(queue.hasNext)

        let j = queue.jumpTo(index: 2)
        #expect(j?.title == "Ep 3")
        #expect(queue.playToken == 3)
        #expect(!queue.hasNext)

        #expect(queue.next() == nil)
        #expect(queue.playToken == 3)

        let prev = queue.previous()
        #expect(prev?.title == "Ep 2")
        #expect(queue.playToken == 4)

        queue.append(QueueItem(key: "k4", title: "Ep 4", target: StreamTarget(localPath: "/d.mp4")))
        #expect(queue.queue.count == 4)

        queue.remove(at: 0)
        #expect(queue.currentIndex == 0)
        #expect(queue.currentItem?.title == "Ep 2")

        queue.clear()
        #expect(queue.queue.isEmpty)
        #expect(queue.currentIndex == -1)
    }

    @Test("RecordingWindowHost emits system fullscreen and tracks PiP/pin state")
    func recordingWindowHostContracts() async {
        let host = RecordingWindowHost()
        var received: [Bool] = []
        host.setPlayerFullscreenListener { received.append($0) }

        #expect(await host.enterPictureInPicture(aspectRatio: 16.0 / 9.0))
        #expect(host.inPictureInPicture)
        #expect(await host.exitPictureInPicture())
        #expect(!host.inPictureInPicture)
        #expect(!(await host.exitPictureInPicture()))

        #expect(await host.setPlayerAlwaysOnTop(true))
        #expect(host.playerAlwaysOnTop)

        host.emitSystemFullscreen(true)
        host.emitSystemFullscreen(false)
        #expect(received == [true, false])

        await host.closePlayer()
        #expect(!host.inPictureInPicture)
        #expect(!host.playerAlwaysOnTop)
        #expect(!host.playerFullscreen)
    }
}

private struct StubHTTPTransport: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        HTTPResponse(statusCode: 404, headers: [:], body: Data())
    }
}
