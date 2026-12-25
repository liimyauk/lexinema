/// LexinemaCore — foundational layer (Phase 1).
///
/// Phase 0 ships a compiling placeholder that exposes version metadata for the
/// app shell's self-check screen. Phase 1 fills this module with models,
/// `SettingsStore`, `SecureStore`, `AppLog`, `ProxyService`, `L10n` and the
/// other core services.
public enum LexinemaCore {
    /// Semantic version of the native rewrite (mirrored in the app's About
    /// panel and the build metadata plist).
    public static let version = "1.3.0"

    /// Human readable identifier used by the Phase 0 placeholder screen.
    public static let moduleName = "LexinemaCore"
}
