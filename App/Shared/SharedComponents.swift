import Foundation

/// Channel and identifiers of the app. Cinevia 1.0 is a paid-up-front purchase in the App Store (Owner 14.12.2026): no
/// in-app purchase, no license check, no own updater. All targets build without private packages (task Engine 55).
enum SharedComponents {
    /// Product ID (feedback, if the optional feedback package is built in)
    static let productIdentifier = "cinevia"

    /// Channel in plain text for diagnostics and control. All targets are App Store targets (build flag APP_STORE).
    static var channelName: String {
        #if APP_STORE
        return "appstore"
        #else
        return "development"
        #endif
    }

    /// App Store page (version 1.0, app ID 6846833034)
    static let storePage = URL(string: "https://apps.apple.com/app/id6846833034")!

}
