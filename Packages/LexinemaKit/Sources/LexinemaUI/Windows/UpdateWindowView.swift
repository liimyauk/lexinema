import LexinemaCore
import LexinemaState
import SwiftUI

// MARK: - UpdateWindowViewModel

/// Observable state machine view model for the standalone Software Update window.
///
/// Binds an `UpdateService`, subscribes through `onStateChanged` (unbound in
/// `deinit`) and republishes the service's phase / release metadata / download
/// progress on the main actor. All phase → headline / action-availability
/// logic lives here so it can be unit-tested offline without SwiftUI.
@Observable
@MainActor
public final class UpdateWindowViewModel {
    // MARK: Bound state (main-actor observable mirrors)

    public private(set) var phase: UpdatePhase = .idle
    public private(set) var phaseError: String?
    public private(set) var downloadError: String?
    public private(set) var latestVersion: String?
    public private(set) var releaseNotes: String?
    public private(set) var downloadedBytes: Int = 0
    public private(set) var totalBytes: Int = 0
    public private(set) var isChecking: Bool = false

    @ObservationIgnored public let service: UpdateService
    @ObservationIgnored private var didTriggerInitialCheck = false

    public init(service: UpdateService) {
        self.service = service
        refreshFromService()
        service.onStateChanged = { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshFromService()
            }
        }
    }

    deinit {
        // `onStateChanged` is `@Sendable` but its storage lives behind the
        // service lock, so clearing it from deinit is safe.
        service.onStateChanged = nil
    }

    /// Pull the latest service snapshot onto the observable mirrors.
    public func refreshFromService() {
        phase = service.phase
        phaseError = service.phaseError
        downloadError = service.downloadError
        latestVersion = service.latestVersion
        releaseNotes = service.releaseNotes
        downloadedBytes = service.downloadedBytes
        totalBytes = service.totalBytes
        isChecking = service.isChecking
    }

    /// Called from `onAppear`: an idle window immediately starts a check.
    public func handleAppear() {
        guard !didTriggerInitialCheck else { return }
        didTriggerInitialCheck = true
        if service.phase == .idle {
            triggerCheck()
        }
    }

    // MARK: Derived presentation

    /// Localized headline for the current phase (mirrors the Dart update window).
    public var headline: String {
        switch phase {
        case .checking, .idle:
            return S.checkingUpdatesEllipsis
        case .available:
            return S.updateAvailable
        case .downloading:
            return S.downloadingUpdates
        case .verifying:
            return S.verifyingUpdate
        case .readyToInstall:
            return S.updateDownloadedAwaitingInstall
        case .preparingToRestart:
            return S.preparingUpdate
        case .installing, .reconstructing:
            return S.installingUpdate
        case .upToDate, .unsupported:
            return S.upToDate
        case .error:
            if let downloadError, !downloadError.isEmpty {
                return "\(S.downloadFailed)\(downloadError)"
            }
            return S.updateCheckFailed
        }
    }

    /// Secondary detail line shown under the headline.
    public var detailText: String {
        switch phase {
        case .available:
            return "\(S.latestVersion) \(latestVersion ?? "")"
        case .upToDate, .unsupported, .error:
            return "\(S.currentVersion) \(UpdateService.displayVersion)"
        default:
            return ""
        }
    }

    /// 0…1 download progress (0 when the total is unknown).
    public var progressFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(downloadedBytes) / Double(totalBytes), 0), 1)
    }

    /// `"12.3 MB / 28.4 MB"`-style byte counter (empty when total ≤ 0).
    public var bytesText: String {
        Self.formatBytesPair(downloaded: downloadedBytes, total: totalBytes)
    }

    public var releaseNotesText: String {
        let trimmed = releaseNotes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? S.noReleaseNotes : trimmed
    }

    // MARK: Action availability

    public var canCheck: Bool { phase != .checking && !isChecking }
    public var canDownload: Bool { phase == .available }
    public var canCancel: Bool { phase == .downloading }
    public var canInstall: Bool { phase == .readyToInstall }
    /// Error phases offer a retry that resumes the last action (check or download).
    public var canRetry: Bool { phase == .error }

    /// Whether the phase renders a spinner row.
    public var showsSpinner: Bool {
        switch phase {
        case .idle, .checking, .downloading, .verifying, .preparingToRestart, .installing, .reconstructing:
            return true
        default:
            return false
        }
    }

    // MARK: Actions

    public func triggerCheck() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.service.checkForUpdates()
            self.refreshFromService()
        }
    }

    public func triggerDownload() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.service.downloadUpdate()
            self.refreshFromService()
        }
    }

    public func triggerCancel() {
        service.cancelDownload()
        refreshFromService()
    }

    public func triggerInstall() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.service.installUpdate()
            self.refreshFromService()
        }
    }

    /// Retry after an error: resume a download when a release was already
    /// resolved, otherwise re-run the feed check.
    public func triggerRetry() {
        if service.asset != nil {
            triggerDownload()
        } else {
            triggerCheck()
        }
    }

    // MARK: Formatting

    /// Formats `(downloaded, total)` into `"1.2 MB / 28.4 MB"` using the
    /// original `_bytesText` thresholds (MB one decimal, KB integer, B raw).
    public static func formatBytesPair(downloaded: Int, total: Int) -> String {
        guard total > 0 else { return "" }
        func fmt(_ value: Int) -> String {
            if value >= 1024 * 1024 {
                return String(format: "%.1f MB", Double(value) / 1024.0 / 1024.0)
            }
            if value >= 1024 {
                return String(format: "%.0f KB", Double(value) / 1024.0)
            }
            return "\(value) B"
        }
        return "\(fmt(max(downloaded, 0))) / \(fmt(total))"
    }
}

// MARK: - UpdateWindowView

/// Standalone native Software Update window covering all 12 `UpdatePhase`
/// states (idle / checking / available / downloading / verifying /
/// readyToInstall / preparingToRestart / installing / reconstructing /
/// upToDate / unsupported / error).
public struct UpdateWindowView: View {
    @Environment(\.colorScheme) private var systemColorScheme
    public let appState: AppState
    private let onClose: (() -> Void)?

    @State private var viewModel: UpdateWindowViewModel

    public init(appState: AppState, onClose: (() -> Void)? = nil) {
        self.appState = appState
        self.onClose = onClose
        _viewModel = State(initialValue: UpdateWindowViewModel(service: appState.updates))
    }

    private var theme: LexTheme {
        LexTheme(
            themeMode: appState.settings.themeMode,
            systemColorScheme: systemColorScheme,
            accentColor: appState.settings.accentColor,
            interfaceStyle: appState.settings.interfaceStyle
        )
    }

    public var body: some View {
        let activeTheme = theme
        AmbientStyleBackdrop(baseColor: activeTheme.palette.settingsBackground) {
            ScrollView(.vertical) {
                UpdateWindowContent(viewModel: viewModel, onClose: onClose)
                    .frame(maxWidth: .infinity)
                    .padding(LexSpace.xl)
            }
        }
        .environment(\.lexTheme, activeTheme)
        .preferredColorScheme(appState.settings.themeMode == .system ? nil : activeTheme.colorScheme)
        .onAppear {
            viewModel.refreshFromService()
            viewModel.handleAppear()
        }
    }
}

// MARK: - Content

private struct UpdateWindowContent: View {
    @Bindable var viewModel: UpdateWindowViewModel
    let onClose: (() -> Void)?
    @Environment(\.lexTheme) private var theme

    private var isZh: Bool { S.currentLanguage == .simplifiedChinese }

    var body: some View {
        VStack(alignment: .leading, spacing: LexSpace.lg) {
            header

            let shape = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
            VStack(alignment: .leading, spacing: LexSpace.md) {
                Text(viewModel.headline)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(theme.palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                detail
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(theme.isClassic ? theme.palette.settingsCard : theme.styledSettingsCard)
            }
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    theme.isClassic ? theme.palette.settingsSeparator : theme.glassBorder,
                    lineWidth: theme.isClassic ? 1 : 0.6
                )
            )
        }
    }

    private var header: some View {
        HStack(spacing: LexSpace.md) {
            LexinemaAppIconView(size: 40, cornerRadius: 10, symbolSize: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(S.softwareUpdate)
                    .font(LexType.headline)
                    .foregroundStyle(theme.palette.textPrimary)
                Text("\(isZh ? "版本" : "Version") \(LexinemaCore.version) · Build \(UpdateService.displayBuild)")
                    .font(LexType.tabularFootnote)
                    .foregroundStyle(theme.palette.textSecondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch viewModel.phase {
        case .idle, .checking:
            spinnerRow(S.checkingUpdatesEllipsis)

        case .available:
            availableBody

        case .downloading:
            downloadingBody

        case .verifying:
            spinnerRow(S.verifyingUpdate)

        case .readyToInstall:
            readyBody

        case .preparingToRestart:
            spinnerRow(S.preparingUpdate)

        case .installing, .reconstructing:
            spinnerRow(S.installingUpdate)

        case .upToDate, .unsupported:
            upToDateBody

        case .error:
            errorBody
        }
    }

    private var availableBody: some View {
        VStack(alignment: .leading, spacing: LexSpace.sm) {
            Text(viewModel.detailText)
                .font(LexType.body.weight(.medium))
                .foregroundStyle(theme.palette.settingsRowTitle)
            Text(viewModel.releaseNotesText)
                .font(LexType.body)
                .lineSpacing(4)
                .foregroundStyle(theme.palette.textSecondary)
                .lineLimit(8)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: LexSpace.sm) {
                Spacer()
                secondaryButton(S.later, action: dismiss)
                primaryButton(S.downloadAction, enabled: viewModel.canDownload, action: viewModel.triggerDownload)
            }
        }
    }

    private var downloadingBody: some View {
        VStack(alignment: .leading, spacing: LexSpace.sm) {
            spinnerRow(S.downloadingUpdates)
            if viewModel.totalBytes > 0 {
                ProgressView(value: viewModel.progressFraction)
                    .tint(theme.accent)
            }
            Text(viewModel.bytesText)
                .font(LexType.tabularFootnote)
                .foregroundStyle(theme.palette.textSecondary)
            HStack {
                Spacer()
                secondaryButton(S.cancelDownload, action: viewModel.triggerCancel)
            }
        }
    }

    private var readyBody: some View {
        VStack(alignment: .leading, spacing: LexSpace.sm) {
            Text(S.installUpdateConfirm)
                .font(LexType.body)
                .lineSpacing(4)
                .foregroundStyle(theme.palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: LexSpace.sm) {
                Spacer()
                secondaryButton(S.later, action: dismiss)
                primaryButton(S.installUpdate, enabled: viewModel.canInstall, action: viewModel.triggerInstall)
            }
        }
    }

    private var upToDateBody: some View {
        VStack(alignment: .leading, spacing: LexSpace.sm) {
            Text(viewModel.detailText)
                .font(LexType.body)
                .foregroundStyle(theme.palette.settingsRowTitle)
            HStack(spacing: LexSpace.sm) {
                Spacer()
                secondaryButton(S.close, action: dismiss)
                primaryButton(S.checkUpdates, enabled: viewModel.canCheck, action: viewModel.triggerCheck)
            }
        }
    }

    private var errorBody: some View {
        VStack(alignment: .leading, spacing: LexSpace.sm) {
            Text(viewModel.detailText)
                .font(LexType.body.weight(.medium))
                .foregroundStyle(theme.palette.settingsRowTitle)
            if let error = viewModel.downloadError, !error.isEmpty {
                Text(S.updateIncompleteHint)
                    .font(LexType.body)
                    .lineSpacing(4)
                    .foregroundStyle(theme.palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let phaseError = viewModel.phaseError, phaseError == "location" {
                Text(isZh
                    ? "当前运行位置不支持直接安装更新，请将应用移动到「应用程序」文件夹后重试。"
                    : "Automatic installation is unavailable from this location. Move Lexinema into /Applications and try again.")
                    .font(LexType.caption)
                    .foregroundStyle(theme.palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: LexSpace.sm) {
                Spacer()
                secondaryButton(S.later, action: dismiss)
                primaryButton(S.retry, enabled: viewModel.canRetry, action: viewModel.triggerRetry)
            }
        }
    }

    private func spinnerRow(_ label: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(label)
                .font(LexType.body)
                .foregroundStyle(theme.palette.textSecondary)
        }
    }

    private func primaryButton(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LexType.body.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .fill(theme.accent)
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LexType.body.weight(.medium))
                .foregroundStyle(theme.palette.textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .fill(theme.styledSettingsSegment)
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                .strokeBorder(theme.glassBorder, lineWidth: 0.75)
                        )
                )
        }
        .buttonStyle(.plain)
    }

    private func dismiss() {
        onClose?()
    }
}
