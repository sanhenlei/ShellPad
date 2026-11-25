import Foundation

/// `{{var}}` 命令模板插值（与 ApexTerm Snippet 同语义）
public enum CommandTemplate {
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let variableRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: "\\{\\{([a-zA-Z0-9_-]+)\\}\\}", options: [])
    }()

    /// Interpolates `{{var}}` placeholders in an arbitrary command string.
    /// `{{date}}` is always resolved to today's local date (yyyy-MM-dd).
    public static func resolved(command: String, context: [String: String]) -> String {
        var result = command
        for (key, val) in context {
            let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanKey.isEmpty {
                result = result.replacingOccurrences(of: "{{\(cleanKey)}}", with: val)
            }
        }

        result = result.replacingOccurrences(of: "{{date}}", with: dateFormatter.string(from: Date()))
        return result
    }

    /// Extracts `{{var}}` placeholder names from an arbitrary command string,
    /// excluding `{{date}}`, preserving first-seen order without duplicates.
    public static func extractVariables(in command: String) -> [String] {
        guard let regex = variableRegex else {
            return []
        }
        let nsString = command as NSString
        let matches = regex.matches(in: command, options: [], range: NSRange(location: 0, length: nsString.length))
        var vars: [String] = []
        for match in matches {
            if match.numberOfRanges > 1 {
                let varName = nsString.substring(with: match.range(at: 1))
                if varName.lowercased() != "date" && !vars.contains(varName) {
                    vars.append(varName)
                }
            }
        }
        return vars
    }

    /// Returns variable placeholders that still require interactive user input given the supplied context.
    public static func unresolvedVariables(in command: String, context: [String: String] = [:]) -> [String] {
        extractVariables(in: command).filter { varName in
            guard let val = context[varName]?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                return true
            }
            return val.isEmpty
        }
    }
}
