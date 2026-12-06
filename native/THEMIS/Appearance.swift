import SwiftUI
import Observation

/// How the app is painted. Glass is the default on iPhone: translucent panels
/// over a dark wash. Classic is the flat, denser look the web player uses, kept
/// as a choice for anyone who prefers it.
@Observable
final class Appearance {
    enum Mode: String, CaseIterable, Identifiable {
        case glass
        case classic

        var id: String { rawValue }

        var title: String {
            switch self {
            case .glass: return "Glass"
            case .classic: return "Classic"
            }
        }

        var detail: String {
            switch self {
            case .glass: return "Translucent panels, softer curves, prism edge"
            case .classic: return "Flat panels, tighter curves"
            }
        }
    }

    static let shared = Appearance()

    private static let key = "themis.appearance"

    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.key) }
    }

    private init() {
        let saved = UserDefaults.standard.string(forKey: Self.key).flatMap(Mode.init(rawValue:))
        // iPhone leads with glass; Android (the web build) leads with classic.
        mode = saved ?? .glass
    }
}
