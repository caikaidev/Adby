#if os(macOS)
import Foundation

/// Recognizes the question at the end of an interactive Git hook output.
///
/// This only decides whether the panel should highlight its answer controls;
/// the controls stay usable while the hook runs, so a missed pattern is not a
/// dead end. Detection intentionally looks at the final line only, because a
/// review document may discuss "y/n" somewhere in its body.
public enum HookPromptDetector {
    public enum Kind: Equatable, Sendable {
        case yesNo
        case confirmation
        /// Password, passphrase, SSH host key or other terminal-only prompt.
        case credential
    }

    public static func detect(_ text: String) -> Kind? {
        let line = lastLine(text)
        guard !line.isEmpty else { return nil }
        if credential(line) { return .credential }
        if yesNo(line) { return .yesNo }
        if confirmation(line) { return .confirmation }
        return nil
    }

    private static func lastLine(_ text: String) -> String {
        let tail = text.suffix(4_096)
        for raw in tail.split(separator: "\n", omittingEmptySubsequences: false).reversed() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { return String(line.suffix(240)) }
        }
        return ""
    }

    private static func yesNo(_ line: String) -> Bool {
        let patterns = [
            #"(?i)\(\s*y\s*/\s*n\s*\)"#,
            #"(?i)\[\s*y\s*/\s*n\s*\]"#,
            #"(?i)\by\s*/\s*n\b"#,
            #"(?i)\bn\s*/\s*y\b"#,
            #"(?i)\(\s*yes\s*/\s*no\s*\)"#,
            #"(?i)\[\s*yes\s*/\s*no\s*\]"#,
            #"(?i)\byes\s*/\s*no\b"#,
            #"[\(\[]\s*是\s*/\s*否\s*[\)\]]"#, // l10n-ignore
            #"\b是\s*/\s*否\b"#, // l10n-ignore
        ]
        return patterns.contains { line.range(of: $0, options: .regularExpression) != nil }
    }

    private static func confirmation(_ line: String) -> Bool {
        let lower = line.lowercased()
        let asks = lower.hasSuffix("?") || lower.hasSuffix("？") ||
            lower.hasSuffix(":") || lower.hasSuffix("：")
        guard asks else { return false }
        let keywords = [
            "confirm", "continue", "proceed", "approve", "submit", "push",
            "are you sure", "go ahead",
            "是否", "确认", "繼續", "继续", "推送", "提交", "允许", "執行", "执行", // l10n-ignore
        ]
        return keywords.contains { lower.contains($0) }
    }

    private static func credential(_ line: String) -> Bool {
        let lower = line.lowercased()
        let patterns = [
            #"password\s*[:：]?\s*$"#,
            #"passphrase\s*[:：]?\s*$"#,
            #"passcode\s*[:：]?\s*$"#,
            #"enter passphrase"#,
            #"enter password"#,
            #"enter username"#,
            #"username for\s"#,
            #"password for\s"#,
            #"verification code"#,
            #"one[ -]?time password"#,
            #"two[ -]?factor"#,
            #"\botp\b"#,
            #"\b2fa\b"#,
            #"are you sure you want to continue connecting"#,
            #"fingerprint"#,
            #"密码\s*[:：]?\s*$"#, // l10n-ignore
            #"口令\s*[:：]?\s*$"#, // l10n-ignore
            #"验证码"#, // l10n-ignore
            #"动态码"#, // l10n-ignore
            #"双重验证"#, // l10n-ignore
            #"指纹"#, // l10n-ignore
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }
}
#endif
