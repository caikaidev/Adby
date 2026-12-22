#if os(macOS)
import AppKit
import CoreText
import SwiftTerm
import XCTest
@testable import Adby

@MainActor
final class TerminalFontTests: XCTestCase {
    func testBundledFontsAndLicensesArePresent() throws {
        for family in TerminalFonts.families {
            for style in TerminalFonts.styles {
                let url = try XCTUnwrap(TerminalFonts.url(family: family, style: style))
                let descriptors = try XCTUnwrap(CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])
                XCTAssertEqual(descriptors.count, 1)
                let name = CTFontDescriptorCopyAttribute(descriptors[0], kCTFontNameAttribute) as? String
                XCTAssertEqual(name, "\(family)-\(style)")
            }
            let license = family == "Hack" ? "LICENSE.md" : "OFL.txt"
            let url = try XCTUnwrap(TerminalFonts.resourceBundle?.url(
                forResource: license, withExtension: nil, subdirectory: "Fonts/\(family)"))
            XCTAssertTrue(try String(contentsOf: url).contains("Copyright"))
        }
    }

    func testFontSelectionSizeAndRealStyleVariants() throws {
        _ = NSApplication.shared
        TerminalFonts.register()
        TerminalFonts.register() // Repeated application must be safe.
        for choice in [TerminalFontChoice.jetBrainsMono, .hack] {
            for size in [9.0, 13.0, 28.0] {
                let font = TerminalPreferences.font(size: size, choice: choice)
                XCTAssertEqual(font.fontName, choice.postScriptName)
                XCTAssertEqual(font.pointSize, size)
                let widths = ["i", "W", "0", " "].map { ($0 as NSString).size(withAttributes: [.font: font]).width }
                for width in widths { XCTAssertEqual(width, widths[0], accuracy: 0.01) }
                for (traits, suffix): (NSFontTraitMask, String) in [
                    (.boldFontMask, "Bold"), (.italicFontMask, "Italic"),
                    ([.boldFontMask, .italicFontMask], "BoldItalic")
                ] {
                    let variant = NSFontManager.shared.convert(font, toHaveTrait: traits)
                    XCTAssertEqual(variant.fontName, choice.postScriptName?.replacingOccurrences(of: "Regular", with: suffix))
                }
            }
        }
        XCTAssertEqual(TerminalPreferences.font(size: 17, choice: .system),
                       NSFont.monospacedSystemFont(ofSize: 17, weight: .regular))
        XCTAssertEqual(TerminalPreferences.font(size: 17, choice: .automatic).pointSize, 17)
    }

    func testPreferencePersistenceAndInvalidValues() throws {
        let suite = "TerminalFontTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(TerminalPreferences.fontChoice(in: defaults), .jetBrainsMono)
        XCTAssertEqual(TerminalPreferences.fontSize(in: defaults), 13)
        for choice in TerminalFontChoice.allCases {
            defaults.set(choice.rawValue, forKey: TerminalPreferences.fontChoiceKey)
            defaults.set(21.0, forKey: TerminalPreferences.fontSizeKey)
            let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
            XCTAssertEqual(TerminalPreferences.fontChoice(in: reopened), choice)
            XCTAssertEqual(TerminalPreferences.fontSize(in: reopened), 21)
        }
        defaults.set("removed-font", forKey: TerminalPreferences.fontChoiceKey)
        XCTAssertEqual(TerminalPreferences.fontChoice(in: defaults), .jetBrainsMono)
        for (input, expected) in [(-100.0, 9.0), (100.0, 28.0), (9.0, 9.0), (28.0, 28.0)] {
            defaults.set(input, forKey: TerminalPreferences.fontSizeKey)
            XCTAssertEqual(TerminalPreferences.fontSize(in: defaults), expected)
        }
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertEqual(TerminalPreferences.normalizedFontSize(value), 13)
        }
    }

    func testLiveFontChangesPreserveShellAndOutput() async throws {
        _ = NSApplication.shared
        let suite = "TerminalFontTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let controller = EmbeddedTerminalController()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            controller.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        controller.start(directory: home.path,
                         environment: ["SHELL": "/bin/sh", "HOME": home.path, "PATH": "/usr/bin:/bin"], serial: "")
        let terminal = try XCTUnwrap(controller.container.subviews.first as? LocalProcessTerminalView)
        XCTAssertEqual(terminal.font, TerminalPreferences.font(size: TerminalPreferences.fontSize()))
        let pid = terminal.process.shellPid
        XCTAssertGreaterThan(pid, 0)
        let marker = "font-check 中文 👩🏽‍💻"
        terminal.feed(text: "\r\n\(marker)\r\n")
        try await Task.sleep(nanoseconds: 100_000_000)
        for choice in TerminalFontChoice.allCases {
            for size in [9.0, 28.0, 13.0] {
                defaults.set(choice.rawValue, forKey: TerminalPreferences.fontChoiceKey)
                defaults.set(size, forKey: TerminalPreferences.fontSizeKey)
                controller.applyPreferences(defaults: defaults)
                XCTAssertEqual(terminal.font, TerminalPreferences.font(size: size, choice: choice))
                XCTAssertEqual(terminal.process.shellPid, pid)
                XCTAssertTrue(terminal.process.running)
                XCTAssertTrue(String(decoding: terminal.getBufferAsData(), as: UTF8.self).contains(marker))
            }
        }
        // Input still reaches the same shell after changing fonts.
        controller.send("printf 'font-input-%s\\n' 'ok'\r")
        for _ in 0..<50 {
            if String(decoding: terminal.getBufferAsData(), as: UTF8.self).contains("font-input-ok") { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(String(decoding: terminal.getBufferAsData(), as: UTF8.self).contains("font-input-ok"))
    }
}
#endif
