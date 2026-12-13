#if os(macOS)
import Foundation

/// Presentation helpers for tool output.
///
/// ACP tool content is often machine-shaped: a JSON object, or a JSON string
/// literal holding escaped JSON (bash commands that print structured data).
/// The transcript should read like Rune's: the human form, not `\"exitCode\"`.
public enum ToolOutputFormat {
    /// The text as it should be read; anything unrecognised passes through.
    public static func display(_ text: String) -> String {
        if let pretty = prettyJSON(text) {
            return pretty
        }
        if let literal = jsonStringLiteral(text) {
            return prettyJSON(literal) ?? literal
        }
        return text
    }

    /// A JSON string literal (`"..."`) decoded to its value.
    static func jsonStringLiteral(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "\"",
              let data = trimmed.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(String.self, from: data) else {
            return nil
        }
        return decoded
    }

    /// An object/array pretty-printed with stable key order.
    static func prettyJSON(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.first == "{" || trimmed.first == "[",
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else {
            return nil
        }
        return String(decoding: pretty, as: UTF8.self)
    }
}
#endif
