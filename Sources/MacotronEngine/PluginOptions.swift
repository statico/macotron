import Foundation

/// Rules about a plugin's declared options that Settings applies.
public enum PluginOptions {
    /// `showIf: { source: "openai" }`, a boolean, or a list of values, keeps an option out
    /// of Settings until every option it names holds one of those values. The
    /// plugin still receives a hidden option's value.
    public static func isVisible(
        _ def: [String: Any], in defs: [String: [String: Any]], settings: [String: Any]
    ) -> Bool {
        guard let conditions = def["showIf"] as? [String: Any] else { return true }
        return conditions.allSatisfy { key, wanted in
            guard let current = (settings[key] ?? defs[key]?["default"]) as? NSObject else { return false }
            return (wanted as? [Any] ?? [wanted]).contains { current.isEqual($0) }
        }
    }
}
