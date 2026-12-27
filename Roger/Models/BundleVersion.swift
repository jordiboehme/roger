import Foundation

extension Bundle {
    /// The marketing version, for example 0.28.0.
    var shortVersion: String {
        infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }
}
