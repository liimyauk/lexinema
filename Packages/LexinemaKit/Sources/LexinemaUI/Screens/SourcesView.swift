import AppKit
import LexinemaCore
import LexinemaSources
import LexinemaState
import SwiftUI

/// Full media source management screen for both `SourceScope.servers`
/// (Emby / Jellyfin / Plex) and `SourceScope.files` (Local / SMB / FTP / WebDAV / NFS).
public struct SourcesView: View {
    @Environment(\.lexTheme) private var theme

    public let appState: AppState
    public let scope: SourceScope
    public let collapsed: Bool
    public let onOpenServerSource: ((SourceConfig) -> Void)?
    public let onOpenFileSource: ((SourceConfig) -> Void)?

    @State private var sort: SourceSort = .added
    @State private var showKindPicker = false
    @State private var editorDraft: SourceEditorRequest?
    @State private var toastMessage: String?
    @State private var cachedNotesById: [String: [String]] = [:]

    public init(
        appState: AppState,
        scope: SourceScope = .servers,
        collapsed: Bool = false,
        onOpenServerSource: ((SourceConfig) -> Void)? = nil,
        onOpenFileSource: ((SourceConfig) -> Void)? = nil
    ) {
        self.appState = appState
        self.scope = scope
        self.collapsed = collapsed
        self.onOpenServerSource = onOpenServerSource
        self.onOpenFileSource = onOpenFileSource
    }

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }
    private var title: String { scope == .servers ? S.servers : S.files }
    private var emptyHint: String { scope == .servers ? S.emptyServersHint : S.emptyFileSourcesHint }

    private var filteredSources: [SourceConfig] {
        let base = appState.sources.sources.filter { SourceDisplayHelpers.matchesScope($0, scope: scope) }
        return SourceDisplayHelpers.sorted(base, by: sort)
    }

    public var body: some View {
        let list = filteredSources

        VStack(spacing: 0) {
            header

            if let toastMessage {
                HStack {
                    Text(toastMessage)
                        .font(LexType.footnote)
                        .foregroundStyle(theme.palette.textPrimary)
                    Spacer()
                    Button { self.toastMessage = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .fill(theme.accent.opacity(0.14))
                )
                .padding(.horizontal, LexSpace.gutter)
                .padding(.bottom, 8)
            }

            if list.isEmpty {
                EmptyStateView(
                    systemImage: scope == .servers ? "server.rack" : "folder.badge.plus",
                    title: emptyHint,
                    actionTitle: isZh ? "添加" : "Add",
                    action: { showKindPicker = true }
                )
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 12) {
                        ForEach(list, id: \.id) { cfg in
                            sourceCard(cfg)
                        }
                    }
                    .padding(.horizontal, LexSpace.gutter)
                    .padding(.top, LexSpace.sm)
                    .padding(.bottom, LexSpace.xxl)
                }
            }
        }
        .background(theme.palette.background)
        .toolbar(.hidden, for: .automatic)
        .confirmationDialog(S.addSourceDialog, isPresented: $showKindPicker) {
            ForEach(SourceDisplayHelpers.addKinds(for: scope), id: \.self) { kind in
                Button(kind == .local ? S.localFolder : kind.label) {
                    editorDraft = SourceEditorRequest(mode: .add(kind: kind))
                }
            }
            Button(S.cancel, role: .cancel) {}
        }
        .sheet(item: $editorDraft) { request in
            SourceEditorSheet(
                appState: appState,
                request: request
            ) { message in
                toastMessage = message
            }
            .environment(\.lexTheme, theme)
        }
        .onAppear {
            rebuildNotesCache()
        }
        .onChange(of: appState.sources.sources) { _, _ in
            rebuildNotesCache()
        }
    }

    private func rebuildNotesCache() {
        var next: [String: [String]] = [:]
        next.reserveCapacity(appState.sources.sources.count)
        for cfg in appState.sources.sources {
            next[cfg.id] = SourceDisplayHelpers.notes(of: cfg)
        }
        cachedNotesById = next
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(LexType.title)
                .foregroundStyle(theme.palette.textPrimary)

            Spacer()

            Menu {
                Button {
                    sort = .added
                } label: {
                    if sort == .added {
                        Label(isZh ? "按添加时间" : "Date Added", systemImage: "checkmark")
                    } else {
                        Text(isZh ? "按添加时间" : "Date Added")
                    }
                }
                Button {
                    sort = .name
                } label: {
                    if sort == .name {
                        Label(isZh ? "按名称" : "Name", systemImage: "checkmark")
                    } else {
                        Text(isZh ? "按名称" : "Name")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                    Text(sort == .added ? (isZh ? "添加时间" : "Added") : (isZh ? "名称" : "Name"))
                        .font(LexType.footnote.weight(.medium))
                }
                .foregroundStyle(theme.palette.textPrimary)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(
                    Capsule()
                        .fill(theme.isClassic ? theme.palette.card : theme.glassSurface)
                        .overlay(Capsule().strokeBorder(theme.glassBorder, lineWidth: theme.cardBorderWidth))
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button {
                showKindPicker = true
            } label: {
                Label(isZh ? "添加" : "Add", systemImage: "plus")
                    .font(LexType.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(Capsule().fill(theme.accent))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, LexSpace.gutter)
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private func sourceCard(_ cfg: SourceConfig) -> some View {
        let online = appState.sources.onlineStatus[cfg.id]
        let needsReauth = appState.sources.needsReauthIds.contains(cfg.id)
        let isProbing = appState.sources.activeProbeIds.contains(cfg.id)
        let notes = cachedNotesById[cfg.id] ?? []
        let hasCustomIcon = cfg.extra["customIcon"]?.isEmpty == false
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)

        return HStack(spacing: 14) {
                // Icon tile
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(theme.palette.card)
                        .frame(width: 44, height: 44)
                    if hasCustomIcon {
                        Image(systemName: SourceDisplayHelpers.systemSymbol(for: cfg))
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(theme.accent)
                    } else {
                        SourceKindIcon(kind: cfg.kind, size: 22)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(cfg.name)
                            .font(LexType.headline)
                            .foregroundStyle(theme.palette.textPrimary)
                            .lineLimit(1)

                        Text(cfg.kind.label)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(theme.palette.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(theme.palette.card))

                        if needsReauth {
                            Text(isZh ? "需重新认证" : "Needs Reauth")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(LexTheme.warning)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(LexTheme.warning.opacity(0.16)))
                        } else if let online {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(online ? LexTheme.success : LexTheme.danger)
                                    .frame(width: 6, height: 6)
                                Text(online ? (isZh ? "在线" : "Online") : (isZh ? "离线" : "Offline"))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(online ? LexTheme.success : LexTheme.danger)
                            }
                        }
                    }

                    Text(cfg.address.isEmpty ? (cfg.kind == .plex ? "plex.tv" : "-") : cfg.address)
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.textSecondary)
                        .lineLimit(1)

                    if !notes.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(notes.prefix(3), id: \.self) { note in
                                Text(note)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(theme.palette.textSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(theme.palette.card.opacity(0.8)))
                            }
                        }
                    }

                    if let err = appState.sources.errorMap[cfg.id], !err.isEmpty {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundStyle(LexTheme.danger)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                // Actions
                HStack(spacing: 6) {
                    if needsReauth && cfg.kind.isServer {
                        Button(S.relogin) {
                            editorDraft = SourceEditorRequest(mode: .reauth(config: cfg))
                        }
                        .font(LexType.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(LexTheme.warning))
                        .buttonStyle(.plain)
                    }

                    Button {
                        Task {
                            let res = await appState.sources.testConnection(for: cfg)
                            toastMessage = res.success
                                ? "\(cfg.name): OK\(res.resolvedAddress.map { " (\($0))" } ?? "")"
                                : "\(cfg.name): \(res.message)"
                        }
                    } label: {
                        Group {
                            if isProbing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "bolt.horizontal.circle")
                                    .font(.system(size: 15))
                            }
                        }
                        .foregroundStyle(theme.palette.textSecondary)
                        .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help(isZh ? "测试连接" : "Test Connection")

                    Button {
                        editorDraft = SourceEditorRequest(mode: .edit(config: cfg))
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 13.5))
                            .foregroundStyle(theme.palette.textSecondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help(S.editAction)

                    Button {
                        Task {
                            await appState.sources.deleteSource(id: cfg.id)
                        }
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13.5))
                            .foregroundStyle(LexTheme.danger)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help(S.delete)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if cfg.kind.isServer {
                    onOpenServerSource?(cfg)
                } else {
                    onOpenFileSource?(cfg)
                }
            }
            .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 14))
            .background(
                shape
                    .fill(theme.isClassic ? theme.palette.card : theme.styledSettingsCard)
            )
            .overlay(
                shape.strokeBorder(
                    theme.isClassic ? theme.palette.divider : theme.glassBorder,
                    lineWidth: theme.isClassic ? 1 : 0.6
                )
            )
    }
}

// MARK: - Source Editor Sheet (All 8 Source Kinds + Plex PIN Flow)

public struct SourceEditorRequest: Identifiable {
    public enum Mode {
        case add(kind: SourceKind)
        case edit(config: SourceConfig)
        case reauth(config: SourceConfig)
    }

    public let id = UUID()
    public let mode: Mode

    public var kind: SourceKind {
        switch mode {
        case .add(let k): return k
        case .edit(let c), .reauth(let c): return c.kind
        }
    }

    public var existing: SourceConfig? {
        switch mode {
        case .add: return nil
        case .edit(let c), .reauth(let c): return c
        }
    }

    public var isReauth: Bool {
        if case .reauth = mode { return true }
        return false
    }
}

private struct SourceEditorSheet: View {
    @Environment(\.lexTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    let appState: AppState
    let request: SourceEditorRequest
    let onSaved: (String) -> Void

    @State private var name = ""
    @State private var address = ""
    @State private var extraAddressesText = ""
    @State private var preferredAddress = ""
    @State private var share = "share"
    @State private var port = "21"
    @State private var exportPath = "/"
    @State private var username = ""
    @State private var password = ""
    @State private var customUserAgent = ""
    @State private var notesText = ""
    @State private var customIcon = ""
    @State private var localPaths: [String] = []

    @State private var errorMessage: String?
    @State private var testStatus: String?
    @State private var testSucceeded: Bool?
    @State private var isTesting = false
    @State private var isSaving = false
    @State private var probedAddress: String?

    // Plex PIN authorization state
    @State private var plexChallenge: PlexAuthChallenge?
    @State private var plexStatus = ""
    @State private var plexToken = ""
    @State private var plexResources: [PlexResource] = []
    @State private var selectedPlexResourceId: String?
    @State private var plexTask: Task<Void, Never>?

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }
    private var kind: SourceKind { request.kind }

    private var sheetTitle: String {
        if request.isReauth { return "\(S.relogin) · \(request.existing?.name ?? kind.label)" }
        if request.existing != nil { return "\(S.editAction) · \(kind.label)" }
        return S.addSourceKind(kind: kind == .local ? S.localFolder : kind.label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LexSpace.md) {
            HStack {
                SourceKindIcon(kind: kind, size: 20)
                Text(sheetTitle)
                    .font(LexType.title)
                    .foregroundStyle(theme.palette.textPrimary)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(theme.palette.textTertiary)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    if kind == .plex {
                        plexSection
                    }

                    labeledField(S.displayName) {
                        TextField(kind.label, text: $name)
                            .textFieldStyle(.roundedBorder)
                    }

                    if kind == .local {
                        localPathsSection
                    } else {
                        labeledField(addressLabel) {
                            TextField(addressPlaceholder, text: $address)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    if kind == .smb {
                        labeledField(S.shareName) {
                            TextField("share", text: $share)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    if kind == .nfs {
                        labeledField(S.exportPath) {
                            TextField("/", text: $exportPath)
                                .textFieldStyle(.roundedBorder)
                        }
                    }
                    if kind == .ftp {
                        labeledField(S.portField) {
                            TextField("21", text: $port)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    if kind != .local {
                        if kind != .plex {
                            labeledField(S.usernameOptional) {
                                TextField("", text: $username)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                        labeledField(kind == .plex ? S.plexTokenField : S.passwordOptional) {
                            SecureField("", text: $password)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    if kind == .emby || kind == .jellyfin || kind == .plex {
                        labeledField(isZh ? "备用地址（每行一个）" : "Fallback Addresses (one per line)") {
                            TextEditor(text: $extraAddressesText)
                                .font(LexType.footnote.monospaced())
                                .frame(height: 62)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.palette.divider, lineWidth: 1))
                        }

                        let candidates = allCandidateAddresses
                        if candidates.count > 1 {
                            labeledField(S.preferredAddress) {
                                Picker("", selection: $preferredAddress) {
                                    Text(S.preferredAddressAuto).tag("")
                                    ForEach(candidates, id: \.self) { addr in
                                        Text(addr).tag(addr)
                                    }
                                }
                                .labelsHidden()
                            }
                        }

                        if kind == .emby || kind == .jellyfin {
                            labeledField(
                                isZh
                                    ? "自定义 User-Agent（可选，适配 115 / emby2Alist 规则）"
                                    : "Custom User-Agent (optional, for 115 / emby2Alist rules)"
                            ) {
                                TextField(LexinemaHTTP.defaultUserAgent, text: $customUserAgent)
                                    .textFieldStyle(.roundedBorder)
                                    .font(LexType.footnote.monospaced())
                            }
                        }
                    }

                    // Custom icon selector
                    labeledField(isZh ? "自定义图标" : "Custom Icon") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                Button {
                                    customIcon = ""
                                } label: {
                                    Text(isZh ? "默认" : "Default")
                                        .font(LexType.caption)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(Capsule().fill(customIcon.isEmpty ? theme.accent : theme.palette.card))
                                        .foregroundStyle(customIcon.isEmpty ? .white : theme.palette.textSecondary)
                                }
                                .buttonStyle(.plain)

                                ForEach(SourceDisplayHelpers.customIconChoices, id: \.key) { choice in
                                    Button {
                                        customIcon = choice.key
                                    } label: {
                                        Image(systemName: choice.symbol)
                                            .font(.system(size: 13))
                                            .frame(width: 28, height: 28)
                                            .background(Circle().fill(customIcon == choice.key ? theme.accent : theme.palette.card))
                                            .foregroundStyle(customIcon == choice.key ? .white : theme.palette.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(choice.label)
                                }
                            }
                        }
                    }

                    labeledField(isZh ? "备注（每行一条）" : "Notes (one per line)") {
                        TextEditor(text: $notesText)
                            .font(LexType.footnote)
                            .frame(height: 52)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.palette.divider, lineWidth: 1))
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(LexType.footnote)
                            .foregroundStyle(LexTheme.danger)
                    }

                    if let testStatus {
                        HStack(spacing: 6) {
                            Image(systemName: testSucceeded == true ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(testSucceeded == true ? LexTheme.success : LexTheme.danger)
                            Text(testStatus)
                                .font(LexType.footnote)
                                .foregroundStyle(theme.palette.textPrimary)
                        }
                    }
                    if let probedAddress {
                        Text(isZh ? "测速选优地址：\(probedAddress)" : "Fastest reachable: \(probedAddress)")
                            .font(LexType.caption)
                            .foregroundStyle(LexTheme.success)
                    }
                }
                .padding(.vertical, 4)
            }

            Divider()

            HStack {
                Button {
                    Task { await runTestConnection() }
                } label: {
                    HStack(spacing: 6) {
                        if isTesting { ProgressView().controlSize(.mini) }
                        Text(isZh ? "测试连接" : "Test Connection")
                    }
                }
                .disabled(isTesting || isSaving)

                Spacer()

                Button(S.cancel) {
                    cancelPlexFlow()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    Task { await saveSource() }
                } label: {
                    HStack(spacing: 6) {
                        if isSaving { ProgressView().controlSize(.mini) }
                        Text(S.save)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)
            }
        }
        .padding(LexSpace.lg)
        .frame(width: 520, height: 610)
        .background(theme.palette.background)
        .onAppear(perform: hydrateDraft)
        .onDisappear { cancelPlexFlow() }
    }

    // MARK: - Subsections

    private var localPathsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(S.rootPath)
                    .font(LexType.caption.weight(.semibold))
                    .foregroundStyle(theme.palette.textSecondary)
                Spacer()
                Button {
                    pickLocalDirectory()
                } label: {
                    Label(S.chooseFolder, systemImage: "folder.badge.plus")
                        .font(LexType.caption.weight(.semibold))
                }
            }

            if localPaths.isEmpty {
                Text(isZh ? "尚未选择目录" : "No folders selected")
                    .font(LexType.footnote)
                    .foregroundStyle(theme.palette.textTertiary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(theme.palette.card))
            } else {
                ForEach(Array(localPaths.enumerated()), id: \.offset) { idx, path in
                    HStack(spacing: 8) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(theme.accent)
                        Text(path)
                            .font(LexType.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            localPaths.remove(at: idx)
                            address = localPaths.first ?? ""
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .foregroundStyle(LexTheme.danger)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(theme.palette.card))
                }
            }
        }
    }

    private var plexSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isZh ? "Plex PIN 授权登录" : "Plex PIN Authorization")
                        .font(LexType.headline)
                        .foregroundStyle(theme.palette.textPrimary)
                    Text(isZh ? "推荐使用浏览器授权自动发现服务器，或直接填入 Token。" : "Authorize in browser to auto-discover servers, or paste a token below.")
                        .font(LexType.caption)
                        .foregroundStyle(theme.palette.textSecondary)
                }
                Spacer()
                Button {
                    startPlexPinFlow()
                } label: {
                    Text(isZh ? "获取授权码" : "Sign in with Plex")
                }
                .buttonStyle(.borderedProminent)
            }

            if let challenge = plexChallenge {
                HStack(spacing: 14) {
                    Text(challenge.pin.code)
                        .font(.system(size: 26, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(theme.palette.card))

                    VStack(alignment: .leading, spacing: 4) {
                        Button(isZh ? "在浏览器中打开授权页" : "Open Authorization Page") {
                            if let url = URL(string: challenge.authorizationUrl) {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        Text(plexStatus.isEmpty ? S.plexPinWaiting : plexStatus)
                            .font(LexType.caption)
                            .foregroundStyle(theme.palette.textSecondary)
                    }
                }
            } else if !plexStatus.isEmpty {
                Text(plexStatus)
                    .font(LexType.caption)
                    .foregroundStyle(plexToken.isEmpty ? theme.palette.textSecondary : LexTheme.success)
            }

            if !plexResources.isEmpty {
                labeledField(isZh ? "选择发现的 Plex 服务器" : "Discovered Plex Servers") {
                    Picker("", selection: $selectedPlexResourceId) {
                        ForEach(plexResources, id: \.clientIdentifier) { res in
                            Text("\(res.name) (\(res.bestConnection?.uri ?? "-"))").tag(Optional(res.clientIdentifier))
                        }
                    }
                    .labelsHidden()
                    .onChange(of: selectedPlexResourceId) { _, newId in
                        guard let res = plexResources.first(where: { $0.clientIdentifier == newId }) else { return }
                        if name.isEmpty { name = res.name }
                        if let best = res.bestConnection?.uri {
                            address = best
                        }
                        let extra = res.connections.map(\.uri).filter { $0 != address }
                        extraAddressesText = extra.joined(separator: "\n")
                        if let access = res.accessToken, !access.isEmpty {
                            password = access
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                .fill(theme.palette.card.opacity(0.65))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).strokeBorder(theme.palette.divider, lineWidth: 0.75))
        )
    }

    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(LexType.caption.weight(.semibold))
                .foregroundStyle(theme.palette.textSecondary)
            content()
        }
    }

    private var addressLabel: String {
        switch kind {
        case .webdav: return S.serverAddressWebdav
        case .emby, .jellyfin: return S.serverAddressEmby
        case .plex: return S.serverAddressPlex
        default: return S.hostField
        }
    }

    private var addressPlaceholder: String {
        switch kind {
        case .emby, .jellyfin: return "http://192.168.1.10:8096"
        case .webdav: return "https://dav.example.com/media"
        case .plex: return "http://192.168.1.10:32400"
        default: return "192.168.1.10"
        }
    }

    private var allCandidateAddresses: [String] {
        var list: [String] = []
        let primary = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !primary.isEmpty { list.append(primary) }
        for line in extraAddressesText.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !list.contains(trimmed) {
                list.append(trimmed)
            }
        }
        return list
    }

    // MARK: - Actions

    private func hydrateDraft() {
        guard let existing = request.existing else { return }
        name = existing.name
        address = existing.address
        username = existing.username
        password = request.isReauth ? "" : existing.password
        share = existing.extra["share"] ?? "share"
        port = existing.extra["port"] ?? "21"
        exportPath = existing.extra["export"] ?? "/"
        customUserAgent = existing.extra["customUserAgent"] ?? ""
        customIcon = existing.extra["customIcon"] ?? ""
        notesText = SourceDisplayHelpers.notes(of: existing).joined(separator: "\n")

        if existing.kind == .local {
            if let raw = existing.extra["local_paths_json"],
               let data = raw.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
               !arr.isEmpty {
                localPaths = arr
            } else if !existing.address.isEmpty {
                localPaths = [existing.address]
            }
        }

        if existing.kind.isServer {
            let plan = decodePlexConnections(existing.extra["connectionsJson"])
            preferredAddress = plan.preferred ?? ""
            let extras = plan.candidates.filter { $0 != existing.address }
            extraAddressesText = extras.joined(separator: "\n")
        }
    }

    private func pickLocalDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            for url in panel.urls {
                let path = url.path
                if !localPaths.contains(path) {
                    localPaths.append(path)
                }
            }
            address = localPaths.first ?? ""
            if name.isEmpty, let first = localPaths.first {
                name = URL(fileURLWithPath: first).lastPathComponent
            }
        }
    }

    private func buildConfig(id: String) -> SourceConfig {
        var extra = request.existing?.extra ?? [:]
        if kind == .local {
            let cleanedPaths = localPaths.isEmpty ? [address].filter { !$0.isEmpty } : localPaths
            if let data = try? JSONSerialization.data(withJSONObject: cleanedPaths),
               let json = String(data: data, encoding: .utf8) {
                extra["local_paths_json"] = json
            }
        }
        if kind == .smb { extra["share"] = share.trimmingCharacters(in: .whitespacesAndNewlines) }
        if kind == .nfs { extra["export"] = exportPath.trimmingCharacters(in: .whitespacesAndNewlines) }
        if kind == .ftp { extra["port"] = port.trimmingCharacters(in: .whitespacesAndNewlines) }
        if kind == .emby || kind == .jellyfin {
            let trimmedUA = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedUA.isEmpty {
                extra["customUserAgent"] = trimmedUA
            } else {
                extra.removeValue(forKey: "customUserAgent")
            }
        }
        if !customIcon.isEmpty {
            extra["customIcon"] = customIcon
        } else {
            extra.removeValue(forKey: "customIcon")
        }
        let encodedNotes = SourceDisplayHelpers.encodeNotes(notesText.components(separatedBy: .newlines))
        if !encodedNotes.isEmpty {
            extra["notes"] = encodedNotes
        } else {
            extra.removeValue(forKey: "notes")
        }
        if kind.isServer {
            let plan = PlexConnectionPlan(
                candidates: allCandidateAddresses,
                preferred: preferredAddress.isEmpty ? nil : preferredAddress
            )
            extra["connectionsJson"] = encodePlexConnections(plan)
            if kind == .plex && !plexToken.isEmpty {
                extra["token"] = plexToken
            }
        }

        let resolvedAddress = kind == .local ? (localPaths.first ?? address) : address
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return SourceConfig(
            id: id,
            kind: kind,
            name: trimmedName.isEmpty ? kind.label : trimmedName,
            address: resolvedAddress.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password.isEmpty ? plexToken : password,
            extra: extra
        )
    }

    private func runTestConnection() async {
        errorMessage = nil
        testStatus = nil
        probedAddress = nil
        if let err = SourceDisplayHelpers.validateDraft(
            kind: kind,
            address: kind == .local ? (localPaths.first ?? address) : address,
            share: share,
            exportPath: exportPath,
            port: port
        ) {
            errorMessage = err
            return
        }

        isTesting = true
        defer { isTesting = false }

        if kind == .emby || kind == .jellyfin {
            let candidates = allCandidateAddresses
            if let best = await appState.sources.probeAddresses(candidates) {
                probedAddress = best
                testSucceeded = true
                testStatus = "OK (\(best))"
                return
            }
            testSucceeded = false
            testStatus = S.serverUnreachableAll
            return
        }

        let draft = buildConfig(id: request.existing?.id ?? "probe-\(UUID().uuidString.prefix(6))")
        let result = await appState.sources.testConnection(for: draft)
        testSucceeded = result.success
        testStatus = result.message
    }

    private func saveSource() async {
        errorMessage = nil
        let effectiveAddr = kind == .local ? (localPaths.first ?? address) : address
        if let err = SourceDisplayHelpers.validateDraft(
            kind: kind,
            address: effectiveAddr,
            share: share,
            exportPath: exportPath,
            port: port
        ) {
            errorMessage = err
            return
        }

        isSaving = true
        defer { isSaving = false }

        do {
            let isEditing = (request.existing != nil)
            let draft = buildConfig(id: request.existing?.id ?? "")
            let saved: SourceConfig
            if isEditing {
                saved = try await appState.sources.updateSource(draft)
            } else {
                saved = try await appState.sources.addSource(draft)
            }

            if saved.kind == .emby || saved.kind == .jellyfin {
                do {
                    _ = try await ServerItemPlaybackHelper.ensureServerLoggedIn(
                        appState: appState,
                        sourceId: saved.id,
                        force: true
                    )
                    onSaved(S.signedInTo(name: saved.name))
                } catch {
                    onSaved(isZh ? "\(saved.name) 已保存，但登录失败：\(error)" : "\(saved.name) saved, login failed: \(error)")
                }
            } else {
                onSaved(isZh ? "已保存 \(saved.name)" : "Saved \(saved.name)")
            }
            dismiss()
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func startPlexPinFlow() {
        cancelPlexFlow()
        plexStatus = S.plexPinWaiting
        plexTask = Task { @MainActor in
            do {
                let deviceId = await appState.deviceIdentity.ensure()
                let challenge = try await appState.sources.beginPlexPinAuth(clientIdentifier: deviceId)
                plexChallenge = challenge
                if let url = URL(string: challenge.authorizationUrl) {
                    NSWorkspace.shared.open(url)
                }
                let pin = try await appState.sources.waitForPlexPinToken { _ in }
                guard let token = pin.authToken, !token.isEmpty else {
                    plexStatus = isZh ? "未收到授权令牌" : "No token returned"
                    return
                }
                plexToken = token
                password = token
                plexStatus = isZh ? "授权成功，正在发现服务器…" : "Authorized! Discovering servers…"

                let client = PlexApiClient(transport: appState.httpTransport, log: appState.log, clientIdentifier: deviceId)
                let resources = try await client.resources(token: token).filter(\.isServer)
                plexResources = resources
                if let first = resources.first {
                    selectedPlexResourceId = first.clientIdentifier
                    if name.isEmpty { name = first.name }
                    if let best = first.bestConnection?.uri {
                        address = best
                    }
                    extraAddressesText = first.connections.map(\.uri).filter { $0 != address }.joined(separator: "\n")
                }
                plexStatus = isZh ? "已发现 \(resources.count) 台 Plex 服务器" : "Found \(resources.count) Plex servers"
            } catch {
                if !Task.isCancelled {
                    plexStatus = isZh ? "授权失败：\(error)" : "Authorization failed: \(error)"
                }
            }
        }
    }

    private func cancelPlexFlow() {
        plexTask?.cancel()
        plexTask = nil
        appState.sources.cancelPlexPinAuth()
    }
}
