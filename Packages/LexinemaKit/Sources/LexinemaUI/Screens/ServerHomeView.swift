import LexinemaState
import SwiftUI

/// Single-server Home screen delegating to `HomeView` with `lockedSourceId`.
public struct ServerHomeView: View {
    public let appState: AppState
    public let sourceId: String
    public var searchTrigger: Int
    public var onCloseBranch: (() -> Void)?
    public var onNavigate: ((MainNavigationDestination) -> Void)?

    public init(
        appState: AppState,
        sourceId: String,
        searchTrigger: Int = 0,
        onCloseBranch: (() -> Void)? = nil,
        onNavigate: ((MainNavigationDestination) -> Void)? = nil
    ) {
        self.appState = appState
        self.sourceId = sourceId
        self.searchTrigger = searchTrigger
        self.onCloseBranch = onCloseBranch
        self.onNavigate = onNavigate
    }

    public var body: some View {
        HomeView(
            appState: appState,
            lockedSourceId: sourceId,
            searchTrigger: searchTrigger,
            onCloseBranch: onCloseBranch,
            onNavigate: onNavigate
        )
    }
}
