import Foundation

/// Per-device identity — port of `services/device_identity_store.dart`.
///
/// The original persists `device.identity` in `NSUserDefaults`: a 24-character
/// URL-safe random string (sample `oeKxUluVXXxL1ZOrTuxB1QmQ`: length 24,
/// alphabet `[A-Za-z0-9_-]`, no padding — 18 random bytes base64url). Generated
/// on first launch, read back afterwards.
public struct DeviceIdentityStore: Sendable {
    public let settings: SettingsStore
    private let generator: @Sendable () -> String

    /// The original sample length (24).
    public static let length = 24

    public static let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"

    /// - Parameter generator: injectable random source; defaults to the system
    ///   CSPRNG. Tests pass a deterministic closure.
    public init(
        settings: SettingsStore,
        generator: (@Sendable () -> String)? = nil
    ) {
        self.settings = settings
        self.generator = generator ?? { DeviceIdentityStore.generate() }
    }

    /// Return the existing value; generate and persist `device.identity` when absent.
    public func ensure() async -> String {
        if let existing = settings.deviceIdentity, !existing.isEmpty { return existing }
        let value = generator()
        await settings.setDeviceIdentity(value)
        return value
    }

    /// Generate an identity with the original shape.
    public static func generate(using random: some RandomNumberGenerator = SystemRandomNumberGenerator()) -> String {
        var rng = random
        var out = ""
        out.reserveCapacity(length)
        for _ in 0..<length {
            let index = Int.random(in: 0..<alphabet.count, using: &rng)
            out.append(alphabet[alphabet.index(alphabet.startIndex, offsetBy: index)])
        }
        return out
    }
}
