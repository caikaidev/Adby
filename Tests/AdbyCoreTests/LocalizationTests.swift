import XCTest
@testable import AdbyCore

final class LocalizationTests: XCTestCase {
    override func tearDown() { Localization.shared.use(.english) }

    func testResolveFollowsSystemOrder() {
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["zh-Hans-CN", "en-US"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["zh-Hant-TW"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["ja-JP", "en-GB", "zh-Hans"]), .english)
        XCTAssertEqual(AppLanguage.resolve(.system, preferredLanguages: ["fr-FR"]), .english)
        XCTAssertEqual(AppLanguage.resolve(.english, preferredLanguages: ["zh-Hans"]), .english)
        XCTAssertEqual(AppLanguage.resolve(.simplifiedChinese, preferredLanguages: ["en"]), .simplifiedChinese)
    }

    func testLookupAndFormatting() {
        Localization.shared.use(.english)
        XCTAssertEqual(L("System"), "System")
        XCTAssertEqual(L("Unknown key %@ · %@", "a", 3), "Unknown key a · 3")
        Localization.shared.use(.simplifiedChinese)
        XCTAssertEqual(L("System"), "跟随系统")
        XCTAssertEqual(L("Inspect"), "检查")
        XCTAssertEqual(L("Exit Inspect"), "退出检查")
        XCTAssertEqual(L("Hide Mirror"), "隐藏镜像")
        XCTAssertEqual(L("[Mirror] %@", "x"), "[镜像] x")
    }

    /// Every `L("…")` key in the sources must have a Chinese translation, the
    /// table must not keep unused keys, and no Chinese may remain in string
    /// literals outside the table.
    func testSourcesAreFullyTranslated() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let table = Localization.loadTable(.simplifiedChinese)
        XCTAssertFalse(table.isEmpty)
        let keyPattern = try NSRegularExpression(pattern: #"\bL\(\s*"((?:[^"\\]|\\.)*)"(?!")"#)
        // Multi-line literal: the closing delimiter's indentation is stripped from every line.
        let multilinePattern = try NSRegularExpression(pattern: #"\bL\(\s*"""\n([\s\S]*?)\n([ \t]*)""""#)
        let hanLiteral = try NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*\p{Han}"#)
        var used = Set<String>()
        var missing: [String] = []
        var untranslated: [String] = []
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let ns = text as NSString
            for m in keyPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let key = Self.unescape(ns.substring(with: m.range(at: 1)))
                used.insert(key)
                if table[key] == nil { missing.append("\(file.lastPathComponent): \(key)") }
            }
            for m in multilinePattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let indent = ns.substring(with: m.range(at: 2))
                let key = Self.unescape(ns.substring(with: m.range(at: 1)).components(separatedBy: "\n")
                    .map { $0.hasPrefix(indent) ? String($0.dropFirst(indent.count)) : $0 }
                    .joined(separator: "\n"))
                used.insert(key)
                if table[key] == nil { missing.append("\(file.lastPathComponent): \(key)") }
            }
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") || trimmed.hasPrefix("*") || line.contains("l10n-ignore") { continue }
                let code = line.components(separatedBy: " // ").first ?? line
                if hanLiteral.firstMatch(in: code, range: NSRange(location: 0, length: (code as NSString).length)) != nil {
                    untranslated.append("\(file.lastPathComponent):\(i + 1): \(trimmed)")
                }
            }
        }
        XCTAssertEqual(missing, [], "keys without a zh-Hans translation")
        XCTAssertEqual(untranslated, [], "Chinese string literals outside Localizable.strings")
        XCTAssertEqual(Set(table.keys).subtracting(used).sorted(), [], "unused zh-Hans keys")
    }

    private static func unescape(_ s: String) -> String {
        var out = ""
        var it = s.makeIterator()
        while let c = it.next() {
            guard c == "\\", let n = it.next() else { out.append(c); continue }
            switch n {
            case "n": out.append("\n")
            case "t": out.append("\t")
            default: out.append(n)
            }
        }
        return out
    }
}
