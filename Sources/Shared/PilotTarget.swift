import Foundation

// In a UI test process Bundle.main belongs to XCTest's generated runner.
// Read the host ID from the plugin where this type was compiled.
private final class PilotBundleMarker: NSObject {}

/// Only the owner-launched Runner offers a multi-app session.
enum PilotTarget: String, CaseIterable, Codable {
    static func checkedHost(_ claimed: String?, runner: String?, plugin: String?) -> String? {
        guard let claimed, !claimed.isEmpty, !claimed.contains("$"),
              runner == claimed + ".pilot.xctrunner", plugin == claimed + ".pilot" else { return nil }
        return claimed
    }

    static let runnerHost: String? = {
        let plugin = Bundle(for: PilotBundleMarker.self)
        return checkedHost(plugin.object(forInfoDictionaryKey: "MuseLinkHostIdentifier") as? String,
                           runner: Bundle.main.bundleIdentifier, plugin: plugin.bundleIdentifier)
    }()

    // The fallback is for a command-line test process. The Runner always
    // requires runnerHost before creating an XCUIApplication.
    static let hostIdentifier = runnerHost ?? Bundle.main.bundleIdentifier ?? "dev.muselink.ios"

    #if targetEnvironment(simulator)
    static let museIdentifier: String? = nil
    case settings = "com.apple.Preferences"
    case calendar = "com.apple.mobilecal"
    #else
    // Source of a possible first handoff only. It must never be a target.
    static let museIdentifier: String? = "com.facebook.hatch"
    case calculator = "com.apple.calculator"
    case clock = "com.apple.mobiletimer"
    #endif
    case maps = "com.apple.Maps"

    // No enumeration of installed apps. Use a public app ID, or the exact
    // identifier of another installed app. Never interpret a URL as an app.
    #if targetEnvironment(simulator)
    static let aliases = ["maps": "com.apple.Maps"]
    static let acceptsBundleIDs = false
    #else
    static let aliases = [
        "calculator": "com.apple.calculator", "clock": "com.apple.mobiletimer",
        "maps": "com.apple.Maps", "weather": "com.apple.weather",
        "calendar": "com.apple.mobilecal", "notes": "com.apple.mobilenotes",
        "reminders": "com.apple.reminders", "safari": "com.apple.mobilesafari",
        "files": "com.apple.DocumentsApp", "translate": "com.apple.Translate",
        "stocks": "com.apple.stocks", "photos": "com.apple.mobileslideshow",
        "contacts": "com.apple.MobileAddressBook", "mail": "com.apple.mobilemail",
        "music": "com.apple.Music", "books": "com.apple.iBooks",
        "podcasts": "com.apple.podcasts", "messages": "com.apple.MobileSMS",
        "settings": "com.apple.Preferences", "appstore": "com.apple.AppStore",
        "pages": "com.apple.Pages", "numbers": "com.apple.Numbers", "keynote": "com.apple.Keynote",
        "freeform": "com.apple.freeform", "preview": "com.apple.Preview",
        "line": "jp.naver.line", "googlemaps": "com.google.Maps",
        "chrome": "com.google.chrome.ios", "gmail": "com.google.Gmail",
        "youtube": "com.google.ios.youtube", "slack": "com.tinyspeck.chatlyio",
        "notion": "notion.id"
    ]
    static let acceptsBundleIDs = true
    #endif

    var title: String {
        switch self {
        #if targetEnvironment(simulator)
        case .settings: return String(localized: "Settings")
        case .calendar: return String(localized: "Calendar")
        #else
        case .calculator: return String(localized: "Calculator")
        case .clock: return String(localized: "Clock")
        #endif
        case .maps: return String(localized: "Maps")
        }
    }

    var canShare: Bool {
        #if targetEnvironment(simulator)
        if self == .settings || self == .calendar { return false }
        #endif
        return true
    }
}
