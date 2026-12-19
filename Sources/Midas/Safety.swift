import Foundation

/// Safety rules enforced in code, independent of what the model decides.
enum Safety {
    typealias Risk = SafetyRisk

    /// Apps the user (or the default list) has put off limits.
    static func isExcluded(_ target: Target) -> Bool {
        SafetyRules.isExcluded(
            appName: target.appName,
            bundleID: target.bundleID,
            excludedEntries: Config.excludedApps
        )
    }

    /// Returns the risk when this tool call needs the user's OK, or nil when it can just run
    /// (harmless, or the user chose "always allow" for it in this app).
    /// `label` is the real visible text of the element or menu item being acted on, when known.
    static func risk(tool: String, input: [String: Any], label: String?, target: Target) -> Risk? {
        SafetyRules.evaluate(
            tool: tool,
            input: input,
            label: label,
            appName: target.appName,
            bundleID: target.bundleID,
            grants: Config.grants
        )
    }

    /// Records "always allow" for this kind of action in this app.
    static func remember(_ risk: Risk) {
        guard risk.canRemember else { return }
        var grants = Config.grants
        if !grants.contains(risk.grantKey) {
            grants.append(risk.grantKey)
            Config.grants = grants
        }
    }

    static func riskyPhrase(in text: String) -> String? {
        SafetyRules.riskyPhrase(in: text)
    }
}
