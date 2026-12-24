import Foundation
import SaneUI

enum OpenSourceRelease {
    /// The Donate destination on the direct download; nil in the App Store and Setapp builds.
    @MainActor
    static var donationURL: URL? {
        #if SETAPP
            return nil
        #else
        // App Store screenshots are taken from the direct build; this hides Donate for that capture.
        if ProcessInfo.processInfo.environment["SANEVIDEO_STORE_SCREENSHOTS"] == "1" {
            return nil
        }
        return SaneDirectSupportCopy.current?.destinationURL
        #endif
    }

    @MainActor
    static func activate() {
        SetappIntegration.activate()
        if !TestEnvironment.isTesting {
            UserDefaults.standard.set(true, forKey: "SANEAPPS_OPEN_SOURCE")
        }
        setenv("SANEAPPS_FORCE_PRO_MODE", "1", 1)
        #if !APP_STORE && !SETAPP
            SaneVideoDirectSupport.install()
        #endif
    }

    #if SETAPP
        // Setapp sells SaneVideo, so this build never calls itself free and names no price.
        static let welcomeIncludedTitle = "Record and edit"
        static let welcomeIncludedPrice = "Every tool included"
        static let welcomeSupportFeatures: [(icon: String, text: String)] = [
            (icon: "checkmark.seal", text: "Every recording and edit tool is included"),
            (icon: "lock.open", text: "Nothing locked. Every tool works from the start"),
            (icon: "square.stack.3d.up", text: "Local export. Your videos stay on your Mac")
        ]
        static let welcomeSupportTitle: String? = nil // SaneUI shows "Included with Setapp"
        static let welcomeSupportPrice: String? = nil // SaneUI shows "Included with your Setapp install"
    #elseif APP_STORE
        static let welcomeIncludedTitle = "Free"
        static let welcomeIncludedPrice = "All features included"
        static let welcomeSupportFeatures: [(icon: String, text: String)] = [
            (icon: "checkmark.seal", text: "Every recording and edit tool is included"),
            (icon: "lock.open", text: "No trial, no paywall, no in-app purchase"),
            (icon: "square.stack.3d.up", text: "Local export. No subscription")
        ]
        static let welcomeSupportTitle = "Free for everyone"
        static let welcomeSupportPrice = "Nothing to buy"
    #else
        static let welcomeIncludedTitle = "Free"
        static let welcomeIncludedPrice = "All features included"
        static let welcomeSupportFeatures = SaneVideoDirectSupport.welcomeSupportFeatures
        static let welcomeSupportTitle = SaneVideoDirectSupport.welcomeSupportTitle
        static let welcomeSupportPrice = SaneVideoDirectSupport.welcomeSupportPrice
    #endif
}
