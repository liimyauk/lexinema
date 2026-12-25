import LexinemaState
import SwiftUI

/// Root view for the main Lexinema macOS window, hosting `AppShellView`.
public struct MainWindowRootView: View {
    public let appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        AppShellView(appState: appState)
    }
}
