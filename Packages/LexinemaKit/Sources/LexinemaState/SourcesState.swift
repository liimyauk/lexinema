import Foundation
import LexinemaCore
import LexinemaDatabase
import LexinemaSources
import Observation

/// Result of testing connectivity for a media source configuration.
public struct SourceConnectionTestResult: Sendable, Equatable {
    public let success: Bool
    public let message: String
    public let resolvedAddress: String?

    public init(success: Bool, message: String, resolvedAddress: String? = nil) {
        self.success = success
        self.message = message
        self.resolvedAddress = resolvedAddress
    }
}

/// Error thrown by `SourcesState` when Plex PIN auth calls are invoked out of order.
public enum PlexAuthError: Error, Sendable, Equatable, CustomStringConvertible {
    case noActiveSession

    public var description: String {
        switch self {
        case .noActiveSession:
            return "No active Plex PIN authorization session"
        }
    }
}

/// Manages all 8 media source types (`local`, `smb`, `ftp`, `webdav`, `nfs`,
/// `emby`, `jellyfin`, `plex`) using the exact persistence contract of the
/// original Flutter app:
/// - `sources.credential_ref` = `"source:\(configId)"` (orphan rows claimed as `"src-\(rowId)"`)
/// - `SettingsStore["source.credentials.\(configId)"]` = `username`
/// - `SettingsStore["source.session.\(configId)"]` = `extra` JSON dictionary
/// - `SettingsStore["source.account.\(accountRef)"]` = shared Plex account token
/// - `SecureStore["source:\(configId):password"]` = `password` (skipped for `.local`)
@Observable
@MainActor
public final class SourcesState {
    public static let credentialRefPrefix = "source:"
    public static let prefSourceCredentialsPrefix = "source.credentials."
    public static let prefSourceSessionPrefix = "source.session."
    public static let prefSourceAccountPrefix = "source.account."

    // MARK: - Observable state

    public private(set) var sources: [SourceConfig] = []
    public private(set) var sourceRowIds: [String: Int] = [:]
    public private(set) var serverViews: [String: [CatalogView]] = [:]
    public private(set) var onlineStatus: [String: Bool] = [:]
    public private(set) var errorMap: [String: String] = [:]
    public private(set) var needsReauthIds: Set<String> = []
    public private(set) var activeProbeIds: Set<String> = []

    /// Active Plex PIN challenge when authorizing a Plex account.
    public private(set) var activePlexChallenge: PlexAuthChallenge?
    public private(set) var isAuthorizingPlex = false

    // MARK: - Dependencies

    @ObservationIgnored public let repository: SourcesRepository
    @ObservationIgnored public let secrets: SecureStore
    @ObservationIgnored public let settings: SettingsModel
    @ObservationIgnored public let registry: MediaServerRegistry
    @ObservationIgnored public let catalogService: RemoteMediaCatalogService
    @ObservationIgnored public let fileBridge: FileBridgeServer
    @ObservationIgnored public let httpTransport: any HTTPTransport
    @ObservationIgnored public let mediaServerClients: MediaServerClients?
    @ObservationIgnored public let log: AppLog?

    @ObservationIgnored private var liveSources: [String: any MediaSource] = [:]
    @ObservationIgnored private var inflightServerViewsIds: Set<String> = []
    @ObservationIgnored private var activePlexAuthService: PlexPinAuthService?
    @ObservationIgnored private var sessionExtrasCache: [String: [String: String]] = [:]
    @ObservationIgnored private let proxyStateBox: SourcesProxyStateBox

    public init(
        repository: SourcesRepository,
        secrets: SecureStore,
        settings: SettingsModel,
        registry: MediaServerRegistry,
        catalogService: RemoteMediaCatalogService,
        fileBridge: FileBridgeServer,
        httpTransport: any HTTPTransport = URLSessionHTTPTransport(),
        mediaServerClients: MediaServerClients? = nil,
        log: AppLog? = nil
    ) {
        self.repository = repository
        self.secrets = secrets
        self.settings = settings
        self.registry = registry
        self.catalogService = catalogService
        self.fileBridge = fileBridge
        self.httpTransport = httpTransport
        self.mediaServerClients = mediaServerClients
        self.log = log
        self.proxyStateBox = SourcesProxyStateBox(
            SourcesProxySnapshot(
                mode: settings.proxyMode,
                systemProxy: settings.systemProxy,
                host: settings.proxyHost,
                port: settings.proxyPort,
                username: settings.proxyUsername
            )
        )
    }

    /// Refresh the thread-safe proxy snapshot read by per-source HTTP transports.
    public func syncProxySnapshot() {
        proxyStateBox.set(
            SourcesProxySnapshot(
                mode: settings.proxyMode,
                systemProxy: settings.systemProxy,
                host: settings.proxyHost,
                port: settings.proxyPort,
                username: settings.proxyUsername
            )
        )
    }

    // MARK: - Key contract helpers

    public static func sourcePasswordKey(for configId: String) -> String {
        "source:\(configId):password"
    }

    public static func sourceCredentialsKey(for configId: String) -> String {
        "\(prefSourceCredentialsPrefix)\(configId)"
    }

    public static func sourceSessionKey(for configId: String) -> String {
        "\(prefSourceSessionPrefix)\(configId)"
    }

    public static func sourceAccountKey(for accountRef: String) -> String {
        "\(prefSourceAccountPrefix)\(accountRef)"
    }

    public static func configId(fromCredentialRef credentialRef: String?) -> String? {
        guard let credentialRef, credentialRef.hasPrefix(credentialRefPrefix) else { return nil }
        let id = String(credentialRef.dropFirst(credentialRefPrefix.count))
        return id.isEmpty ? nil : id
    }

    // MARK: - Filtered views

    /// All configured media server sources (`emby`, `jellyfin`, `plex`).
    public var serverSources: [SourceConfig] {
        sources.filter { $0.kind.isServer }
    }

    /// Server sources visible in the sidebar (`server-sidebar-visible-<id>`).
    public var visibleServerSources: [SourceConfig] {
        serverSources.filter { settings.isSourceVisibleInSidebar($0.id, isServer: true) }
    }

    /// All configured file sources (`local`, `smb`, `ftp`, `webdav`, `nfs`).
    public var fileSources: [SourceConfig] {
        sources.filter { $0.kind.isFile }
    }

    /// File sources visible in the sidebar (`file-source-sidebar-visible-<id>`).
    public var visibleFileSources: [SourceConfig] {
        fileSources.filter { settings.isSourceVisibleInSidebar($0.id, isServer: false) }
    }

    /// Return the SQLite `sources.id` row id for a `configId`, if persisted.
    public func rowId(for configId: String) -> Int? {
        sourceRowIds[configId] ?? Int(configId)
    }

    /// Return the live `MediaSource` instance for a config ID if already built.
    public func liveSource(for id: String) -> (any MediaSource)? {
        liveSources[id]
    }

    /// Build or retrieve the live `MediaSource` for a configuration.
    @discardableResult
    public func ensureLiveSource(for config: SourceConfig) async -> any MediaSource {
        if let existing = liveSources[config.id] {
            return existing
        }
        let instance = makeSourceInstance(for: config)
        liveSources[config.id] = instance
        if config.kind.isServer {
            await registry.register(sourceId: config.id, source: instance)
        }
        return instance
    }

    // MARK: - Load & CRUD

    /// Load all persisted sources from `SourcesRepository`, claiming orphan rows
    /// without a valid `"source:..."` `credential_ref`, and hydrating username /
    /// session extra from `SettingsStore` and passwords from `SecureStore`.
    public func load() async {
        syncProxySnapshot()
        let rows = repository.all()

        struct PreparedSourceRow {
            let rowId: Int
            let resolvedId: String
            let kind: SourceKind
            let name: String
            let address: String
            let username: String
            let extra: [String: String]
            let needsReauth: Bool
        }

        var prepared: [PreparedSourceRow] = []
        prepared.reserveCapacity(rows.count)
        var nonLocalIds: [String] = []

        for row in rows {
            guard let rowId = row.id else { continue }
            var configId = Self.configId(fromCredentialRef: row.credentialRef)
            var patchedRef = false
            if configId == nil {
                configId = "src-\(rowId)"
                repository.update(row.copyWith(credentialRef: "\(Self.credentialRefPrefix)\(configId!)"))
                patchedRef = true
            }
            guard let resolvedId = configId else { continue }

            let kind = SourceKind.fromString(row.type)
            let address = row.localPath ?? row.baseUrl ?? ""
            let username = (settings.store.raw(Self.sourceCredentialsKey(for: resolvedId)) as? String) ?? ""
            var extra = decodeSessionExtra(configId: resolvedId)

            // `connections_json` column is authoritative; backfill into session extra when absent.
            if let connectionsJson = row.connectionsJson,
               !connectionsJson.isEmpty,
               extra["connectionsJson"] == nil {
                extra["connectionsJson"] = connectionsJson
            }

            // Backfill remote_user_id column from legacy session extra when missing.
            if !patchedRef,
               row.remoteUserId == nil,
               let userId = extra["userId"],
               !userId.isEmpty,
               kind.isServer,
               let latestRow = repository.byId(rowId) {
                repository.update(latestRow.copyWith(remoteUserId: userId))
            }

            if kind != .local {
                nonLocalIds.append(resolvedId)
            }
            prepared.append(PreparedSourceRow(
                rowId: rowId,
                resolvedId: resolvedId,
                kind: kind,
                name: row.name,
                address: address,
                username: username,
                extra: extra,
                needsReauth: row.needsReauth
            ))
        }

        // Read all non-local Keychain passwords concurrently.
        let secretStore = secrets
        var passwordsById: [String: String] = [:]
        passwordsById.reserveCapacity(nonLocalIds.count)
        if !nonLocalIds.isEmpty {
            await withTaskGroup(of: (String, String).self) { group in
                for id in nonLocalIds {
                    let key = Self.sourcePasswordKey(for: id)
                    group.addTask {
                        let pw = await secretStore.read(key) ?? ""
                        return (id, pw)
                    }
                }
                for await (id, pw) in group {
                    passwordsById[id] = pw
                }
            }
        }

        var loaded: [SourceConfig] = []
        loaded.reserveCapacity(prepared.count)
        var rowMap: [String: Int] = [:]
        var reauth = Set<String>()
        var nextExtrasCache: [String: [String: String]] = [:]

        for item in prepared {
            let password = item.kind == .local ? "" : (passwordsById[item.resolvedId] ?? "")
            let config = SourceConfig(
                id: item.resolvedId,
                kind: item.kind,
                name: item.name,
                address: item.address,
                username: item.username,
                password: password,
                extra: item.extra
            )
            loaded.append(config)
            rowMap[item.resolvedId] = item.rowId
            nextExtrasCache[item.resolvedId] = item.extra
            if item.needsReauth {
                reauth.insert(item.resolvedId)
            }
            if config.kind.isServer {
                let live = makeSourceInstance(for: config)
                liveSources[item.resolvedId] = live
                await registry.register(sourceId: item.resolvedId, source: live)
            }
        }

        sessionExtrasCache = nextExtrasCache
        sources = loaded
        sourceRowIds = rowMap
        needsReauthIds = reauth
    }

    /// Insert a new source configuration (any of the 8 kinds), preserving caller-supplied
    /// `id` when non-empty or generating a stable `"\(kind.wire)-\(shortUUID)"` id.
    @discardableResult
    public func addSource(_ draft: SourceConfig) async throws -> SourceConfig {
        let trimmedId = draft.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let configId = trimmedId.isEmpty ? Self.generateConfigId(for: draft.kind) : trimmedId

        var saved = draft
        saved.id = configId

        let row = Self.row(from: saved, id: nil, sortOrder: sources.count)
        let rowId = repository.insert(row)
        sourceRowIds[configId] = rowId

        await writeSourcePrefKeys(for: saved)
        if saved.kind != .local && !saved.password.isEmpty {
            try await secrets.write(Self.sourcePasswordKey(for: configId), saved.password)
        }

        sessionExtrasCache[configId] = saved.extra
        sources.append(saved)
        if saved.kind.isServer {
            let live = makeSourceInstance(for: saved)
            liveSources[configId] = live
            await registry.register(sourceId: configId, source: live)
        }
        log?.info(AppLog.source(saved.kind.wire), "Added source=\(configId) name=\(saved.name)")
        return saved
    }

    /// Update an existing source configuration and rebuild its live instance.
    @discardableResult
    public func updateSource(_ updated: SourceConfig) async throws -> SourceConfig {
        guard let index = sources.firstIndex(where: { $0.id == updated.id }) else {
            return updated
        }
        let configId = updated.id
        let rowId = sourceRowIds[configId] ?? Int(configId)
        let existing = rowId.flatMap { repository.byId($0) }

        if let rowId {
            let row = Self.row(
                from: updated,
                id: rowId,
                sortOrder: existing?.sortOrder ?? index,
                needsReauth: needsReauthIds.contains(configId)
            )
            repository.update(row)
            sourceRowIds[configId] = rowId
        }

        await writeSourcePrefKeys(for: updated)
        if updated.kind != .local {
            if updated.password.isEmpty {
                await secrets.delete(Self.sourcePasswordKey(for: configId))
            } else {
                try await secrets.write(Self.sourcePasswordKey(for: configId), updated.password)
            }
        }

        if let oldLive = liveSources.removeValue(forKey: configId) {
            await oldLive.close()
        }
        await registry.remove(sourceId: configId)
        await catalogService.invalidate(configId)

        sessionExtrasCache[configId] = updated.extra
        sources[index] = updated
        if updated.kind.isServer {
            let live = makeSourceInstance(for: updated)
            liveSources[configId] = live
            await registry.register(sourceId: configId, source: live)
        }
        log?.info(AppLog.source(updated.kind.wire), "Updated source=\(configId)")
        return updated
    }

    /// Remove a source, delete its Keychain password, clear `source.credentials.*`
    /// and `source.session.*` keys, close live connections, and drop cached catalogs.
    public func deleteSource(id: String) async {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        let removed = sources.remove(at: index)

        if let rowId = sourceRowIds.removeValue(forKey: id) ?? Int(id) {
            repository.delete(rowId)
        }
        await clearSourcePrefKeys(for: id)
        await secrets.delete(Self.sourcePasswordKey(for: id))
        if let live = liveSources.removeValue(forKey: id) {
            await live.close()
        }
        await registry.remove(sourceId: id)
        await catalogService.invalidate(id)

        sessionExtrasCache.removeValue(forKey: id)
        onlineStatus.removeValue(forKey: id)
        errorMap.removeValue(forKey: id)
        needsReauthIds.remove(id)
        activeProbeIds.remove(id)
        serverViews.removeValue(forKey: id)
        inflightServerViewsIds.remove(id)
        settings.setSourceVisibleInSidebar(id, isServer: removed.kind.isServer, visible: true)
        if settings.pinnedServerSourceId == id {
            settings.pinnedServerSourceId = nil
        }
        log?.info(AppLog.source(removed.kind.wire), "Removed source=\(id)")
    }

    // MARK: - Secrets & Plex Account Tokens

    /// Read the secret password/token for a source from `SecureStore` (`source:<id>:password`).
    public func readSecret(for sourceId: String) async -> String? {
        await secrets.read(Self.sourcePasswordKey(for: sourceId))
    }

    /// Update the secret password/token for a source in `SecureStore` and memory.
    public func saveSecret(_ secret: String, for sourceId: String) async throws {
        if secret.isEmpty {
            await secrets.delete(Self.sourcePasswordKey(for: sourceId))
        } else {
            try await secrets.write(Self.sourcePasswordKey(for: sourceId), secret)
        }
        if let index = sources.firstIndex(where: { $0.id == sourceId }) {
            sources[index].password = secret
        }
    }

    /// Read a shared cross-source account token (e.g. Plex) from `SettingsStore` (`source.account.<accountRef>`).
    public func readAccountToken(_ accountRef: String) -> String? {
        let token = settings.store.raw(Self.sourceAccountKey(for: accountRef)) as? String
        guard let token, !token.isEmpty else { return nil }
        return token
    }

    /// Persist a shared cross-source account token (`source.account.<accountRef>`).
    public func writeAccountToken(_ accountRef: String, token: String) async {
        await settings.store.setValue(Self.sourceAccountKey(for: accountRef), token)
    }

    /// Delete a shared cross-source account token (`source.account.<accountRef>`).
    public func deleteAccountToken(_ accountRef: String) async {
        await settings.store.removeValue(Self.sourceAccountKey(for: accountRef))
    }

    // MARK: - Lightweight session persistence (no reconnect / no UI redraw)

    /// Persist refreshed server session fields (`accessToken`, `userId`, etc.)
    /// in place without closing the live source connection, invalidating catalog
    /// caches, or mutating the `@Observable` `sources` array.
    public func persistSessionExtra(sourceId: String, extra: [String: String]) {
        guard !extra.isEmpty else { return }
        let baseExtra = sessionExtrasCache[sourceId]
            ?? sources.first(where: { $0.id == sourceId })?.extra
            ?? [:]
        var merged = baseExtra
        for (key, value) in extra {
            merged[key] = value
        }
        guard merged != baseExtra else { return }
        sessionExtrasCache[sourceId] = merged

        if let rowId = rowId(for: sourceId),
           let latestRow = repository.byId(rowId),
           SourceKind.fromString(latestRow.type).isServer,
           let userId = merged["userId"],
           !userId.isEmpty,
           latestRow.remoteUserId != userId {
            repository.update(latestRow.copyWith(remoteUserId: userId))
        }

        let sessionKey = Self.sourceSessionKey(for: sourceId)
        if let data = try? JSONSerialization.data(withJSONObject: merged, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            let store = settings.store
            Task {
                await store.setValue(sessionKey, json)
            }
        }
    }

    // MARK: - Reauth & Cache invalidation

    public func markNeedsReauth(_ sourceId: String, _ needsReauth: Bool) {
        if needsReauth {
            needsReauthIds.insert(sourceId)
            onlineStatus[sourceId] = false
        } else {
            needsReauthIds.remove(sourceId)
        }
        if let rowId = rowId(for: sourceId) {
            repository.setNeedsReauth(rowId, needsReauth)
        }
    }

    public func setOnlineState(_ sourceId: String, online: Bool, error: String? = nil) {
        onlineStatus[sourceId] = online
        if let error, !error.isEmpty {
            errorMap[sourceId] = error
        } else {
            errorMap.removeValue(forKey: sourceId)
        }
    }

    public func invalidateCatalog(sourceId: String) async {
        await catalogService.invalidate(sourceId)
    }

    public func invalidateAllCatalogs() async {
        await catalogService.clear()
    }

    // MARK: - Shared Server Library Views

    /// Store the latest library view list for a media server only when changed.
    public func updateServerViews(sourceId: String, views: [CatalogView]) {
        guard serverViews[sourceId] != views else { return }
        serverViews[sourceId] = views
    }

    /// Lazily fetch and cache a server's library views with concurrent-request deduplication.
    public func ensureServerViewsLoaded(sourceId: String, force: Bool = false) async {
        if !force, let existing = serverViews[sourceId], !existing.isEmpty {
            return
        }
        guard !inflightServerViewsIds.contains(sourceId) else { return }
        guard let config = sources.first(where: { $0.id == sourceId && $0.kind.isServer }) else {
            return
        }

        inflightServerViewsIds.insert(sourceId)
        defer { inflightServerViewsIds.remove(sourceId) }

        let live = await ensureLiveSource(for: config)
        do {
            if let plex = live as? PlexSource {
                let views = try await plex.catalogViews()
                setOnlineState(sourceId, online: true)
                updateServerViews(sourceId: sourceId, views: views)
            } else if let jellyfin = live as? JellyfinEmbySource {
                try await jellyfin.ensureLogin()
                markNeedsReauth(sourceId, false)
                setOnlineState(sourceId, online: true)
                let views = try await catalogService.views(for: jellyfin, force: force)
                updateServerViews(sourceId: sourceId, views: views)
            }
        } catch let authErr as JellyfinAuthException {
            markNeedsReauth(sourceId, true)
            setOnlineState(sourceId, online: false, error: authErr.message)
        } catch {
            setOnlineState(sourceId, online: false, error: "\(error)")
        }
    }

    // MARK: - Multi-address probing & Connection tests

    /// Probe candidate server base URLs concurrently and return the first reachable base.
    public func probeAddresses(_ candidates: [String], timeout: TimeInterval = 2.0) async -> String? {
        await probeServerAddressesConcurrently(candidates, transport: httpTransport, timeout: timeout)
    }

    /// Test connectivity for a source configuration across all 8 kinds.
    @discardableResult
    public func testConnection(for config: SourceConfig) async -> SourceConnectionTestResult {
        activeProbeIds.insert(config.id)
        defer { activeProbeIds.remove(config.id) }

        do {
            switch config.kind {
            case .local:
                let path = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                guard exists && isDir.boolValue else {
                    let result = SourceConnectionTestResult(success: false, message: S.fileGone)
                    setOnlineState(config.id, online: false, error: result.message)
                    return result
                }
                setOnlineState(config.id, online: true)
                return SourceConnectionTestResult(success: true, message: "OK", resolvedAddress: path)

            case .emby, .jellyfin:
                let candidates = Self.candidateAddresses(for: config)
                if let reachable = await probeAddresses(candidates) {
                    setOnlineState(config.id, online: true)
                    return SourceConnectionTestResult(success: true, message: "OK", resolvedAddress: reachable)
                }
                let result = SourceConnectionTestResult(success: false, message: S.serverUnreachableAll)
                setOnlineState(config.id, online: false, error: result.message)
                return result

            case .plex:
                let source = makeSourceInstance(for: config)
                defer {
                    Task { await source.close() }
                }
                if let plex = source as? PlexSource, let base = try await plex.serverBase() {
                    setOnlineState(config.id, online: true)
                    return SourceConnectionTestResult(success: true, message: "OK", resolvedAddress: base)
                }
                let result = SourceConnectionTestResult(success: false, message: S.serverUnreachableAll)
                setOnlineState(config.id, online: false, error: result.message)
                return result

            case .smb, .ftp, .webdav, .nfs, .remoteFiles:
                let source = makeSourceInstance(for: config)
                defer {
                    Task { await source.close() }
                }
                _ = try await source.list("")
                setOnlineState(config.id, online: true)
                return SourceConnectionTestResult(success: true, message: "OK", resolvedAddress: config.address)
            }
        } catch {
            let message = "\(error)"
            setOnlineState(config.id, online: false, error: message)
            return SourceConnectionTestResult(success: false, message: message)
        }
    }

    // MARK: - Plex PIN Authorization

    /// Begin a Plex PIN authorization flow and expose the active challenge URL.
    public func beginPlexPinAuth(clientIdentifier: String) async throws -> PlexAuthChallenge {
        let client = PlexApiClient(
            transport: httpTransport,
            log: log,
            clientIdentifier: clientIdentifier
        )
        let service = PlexPinAuthService(client: client)
        activePlexAuthService = service
        isAuthorizingPlex = true
        do {
            let challenge = try await service.begin()
            activePlexChallenge = challenge
            return challenge
        } catch {
            isAuthorizingPlex = false
            activePlexChallenge = nil
            activePlexAuthService = nil
            throw error
        }
    }

    /// Wait for the user to approve the active Plex PIN challenge.
    public func waitForPlexPinToken(onPoll: (@Sendable (PlexPin) -> Void)? = nil) async throws -> PlexPin {
        guard let service = activePlexAuthService else {
            throw PlexAuthError.noActiveSession
        }
        defer {
            isAuthorizingPlex = false
            activePlexAuthService = nil
        }
        let pin = try await service.waitForToken(onPoll: onPoll)
        activePlexChallenge = nil
        return pin
    }

    public func cancelPlexPinAuth() {
        isAuthorizingPlex = false
        activePlexAuthService = nil
        activePlexChallenge = nil
    }

    // MARK: - Source factory & serialization

    private func makeSourceInstance(for config: SourceConfig) -> any MediaSource {
        switch config.kind {
        case .local:
            return LocalSource(config: config)
        case .smb:
            return SmbSource(config: config, bridge: fileBridge, log: log)
        case .ftp:
            return FtpSource(config: config, log: log)
        case .webdav:
            return WebDavSource(config: config, transport: httpTransport, log: log)
        case .nfs:
            return NfsSource(config: config, bridge: fileBridge, log: log)
        case .emby, .jellyfin:
            return JellyfinEmbySource(config: config, transport: serverTransport(for: config), log: log)
        case .plex:
            return PlexSource(config: config, transport: serverTransport(for: config), log: log)
        case .remoteFiles:
            return LocalSource(config: config)
        }
    }

    private func serverTransport(for config: SourceConfig) -> any HTTPTransport {
        guard let clients = mediaServerClients else {
            return httpTransport
        }
        syncProxySnapshot()
        let userAgent = LexinemaHTTP.userAgent(for: config.extra)
        let sourceProxyMode = SourceProxyMode.fromWire(config.extra["proxyMode"])
        let proxyOverride: (@Sendable () -> ProxySettings?)?
        if sourceProxyMode == .follow {
            proxyOverride = nil
        } else {
            let box = proxyStateBox
            proxyOverride = {
                let snap = box.get()
                return ProxyService.effectiveProxy(
                    mode: snap.mode,
                    sourceOverride: sourceProxyMode,
                    systemProxy: snap.systemProxy,
                    host: snap.host,
                    port: snap.port,
                    username: snap.username
                )
            }
        }
        return clients.create(
            subsystem: AppLog.source(config.kind.wire),
            proxyOverride: proxyOverride,
            userAgentOverride: userAgent
        )
    }

    private func writeSourcePrefKeys(for config: SourceConfig) async {
        let credKey = Self.sourceCredentialsKey(for: config.id)
        if config.username.isEmpty {
            await settings.store.removeValue(credKey)
        } else {
            await settings.store.setValue(credKey, config.username)
        }
        let sessionKey = Self.sourceSessionKey(for: config.id)
        if config.extra.isEmpty {
            await settings.store.removeValue(sessionKey)
        } else if let data = try? JSONSerialization.data(withJSONObject: config.extra, options: [.sortedKeys]),
                  let json = String(data: data, encoding: .utf8) {
            await settings.store.setValue(sessionKey, json)
        }
    }

    private func clearSourcePrefKeys(for configId: String) async {
        await settings.store.removeValue(Self.sourceCredentialsKey(for: configId))
        await settings.store.removeValue(Self.sourceSessionKey(for: configId))
    }

    private func decodeSessionExtra(configId: String) -> [String: String] {
        guard let raw = settings.store.raw(Self.sourceSessionKey(for: configId)) as? String,
              !raw.isEmpty,
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var out: [String: String] = [:]
        for (key, value) in object {
            if let str = value as? String {
                out[key] = str
            } else if let num = value as? NSNumber {
                out[key] = num.stringValue
            }
        }
        return out
    }

    private static func generateConfigId(for kind: SourceKind) -> String {
        "\(kind.wire)-\(UUID().uuidString.prefix(8).lowercased())"
    }

    private static func candidateAddresses(for config: SourceConfig) -> [String] {
        var list: [String] = []
        let primary = config.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty { list.append(primary) }
        let rawConnections = config.extra["connectionsJson"] ?? config.extra["connections_json"]
        if let rawConnections,
           let data = rawConnections.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) {
            if let arr = parsed as? [String] {
                for item in arr where !item.isEmpty && !list.contains(item) {
                    list.append(item)
                }
            } else if let objs = parsed as? [[String: Any]] {
                for obj in objs {
                    if let url = obj["uri"] as? String ?? obj["address"] as? String,
                       !url.isEmpty, !list.contains(url) {
                        list.append(url)
                    }
                }
            }
        }
        return list
    }

    private static func row(
        from config: SourceConfig,
        id: Int?,
        sortOrder: Int,
        needsReauth: Bool = false
    ) -> SourceRow {
        let localPath = config.kind == .local ? config.address : nil
        let baseUrl = config.address.isEmpty ? nil : config.address
        let remoteUserId = config.kind.isServer ? config.extra["userId"] : nil
        let connectionsJson = config.extra["connectionsJson"] ?? config.extra["connections_json"]
        return SourceRow(
            id: id,
            type: config.kind.wire,
            name: config.name,
            baseUrl: baseUrl,
            localPath: localPath,
            localPathsJson: config.extra["local_paths_json"],
            credentialRef: "\(credentialRefPrefix)\(config.id)",
            remoteUserId: remoteUserId,
            needsReauth: needsReauth,
            enabled: config.extra["enabled"] != "false",
            showInSidebar: config.extra["show_in_sidebar"] != "false",
            sortOrder: sortOrder,
            connectionsJson: connectionsJson
        )
    }
}

private struct SourcesProxySnapshot: Sendable {
    var mode: ProxyMode
    var systemProxy: ProxySettings
    var host: String
    var port: Int
    var username: String
}

private final class SourcesProxyStateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: SourcesProxySnapshot

    init(_ snapshot: SourcesProxySnapshot) {
        self.snapshot = snapshot
    }

    func get() -> SourcesProxySnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    func set(_ newValue: SourcesProxySnapshot) {
        lock.lock()
        defer { lock.unlock() }
        snapshot = newValue
    }
}
