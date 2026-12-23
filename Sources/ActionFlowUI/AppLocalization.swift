import Foundation
import ActionFlowCore

/// The only place that translates text. Everything the interface shows goes through it, so the interface
/// is always entirely in one language: the one macOS picks for the app from the user's preferences.
/// Text without a translation, such as text written by the user, is returned unchanged.
enum AppLocalization {
    static let supportedLanguages = ["en", "zh-Hans"]

    static let language: String = {
        // For tests and offscreen rendering.
        if let forced = ProcessInfo.processInfo.environment["ACTIONFLOW_LANGUAGE"], supportedLanguages.contains(forced) { return forced }
        return Bundle.preferredLocalizations(from: supportedLanguages).first ?? supportedLanguages[0]
    }()

    /// The app contains the tables itself. Tests and `swift run` have them in the package's bundle, whose
    /// accessor would leave the path of the build folder in a release.
    private static let table: Bundle = {
        #if DEBUG
        let bundles = [Bundle.main, .module]
        #else
        let bundles = [Bundle.main]
        #endif
        for bundle in bundles {
            // The package manager builds folders with lowercase names.
            for name in [language, language.lowercased()] {
                if let url = bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: name),
                   let table = Bundle(url: url.deletingLastPathComponent()) { return table }
            }
        }
        return .main
    }()

    static func text(_ key: String) -> String {
        table.localizedString(forKey: key, value: key, table: nil)
    }

    static func text(_ message: LocalizableMessage) -> String {
        message.rendered { text($0) }
    }

    /// Translates a printf-style key and fills it in.
    static func format(_ key: String, _ arguments: any CVarArg...) -> String {
        String(format: text(key), arguments: arguments)
    }
}

extension AutomationRule {
    /// Built-in rules are in English. A copy in the interface language, for adding it to the user's rules.
    var localized: AutomationRule {
        var copy = self
        copy.name = AppLocalization.text(name)
        copy.group = AppLocalization.text(group)
        for index in copy.actions.indices {
            switch copy.actions[index].content {
            case .notification(let text): copy.actions[index].content = .notification(AppLocalization.text(text))
            case .insertText(let text): copy.actions[index].content = .insertText(AppLocalization.text(text))
            default: break
            }
        }
        return copy
    }
}
