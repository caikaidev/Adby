import XCTest

/// Package hygiene: every external dependency is pinned exactly and the resolved
/// lock agrees with the manifest. A floating requirement lets `swift package
/// resolve` change shipped behavior without a code review.
final class ManifestPinTests: XCTestCase {
    private struct DeclaredDependency {
        let url: String
        let kind: String
        let requirement: String

        var identity: String {
            var name = url.split(separator: "/").last.map(String.init) ?? url
            if name.hasSuffix(".git") { name.removeLast(4) }
            return name.lowercased()
        }

        var normalizedURL: String {
            url.hasSuffix(".git") ? String(url.dropLast(4)).lowercased() : url.lowercased()
        }
    }

    private struct Pin {
        let identity: String
        let location: String
        let version: String?
        let revision: String?

        var normalizedURL: String {
            location.hasSuffix(".git") ? String(location.dropLast(4)).lowercased() : location.lowercased()
        }
    }

    private func packageRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func declaredDependencies() throws -> [DeclaredDependency] {
        let manifest = try String(contentsOf: packageRoot().appendingPathComponent("Package.swift"), encoding: .utf8)
        let pattern = #"\.package\s*\(\s*url\s*:\s*"([^"]+)"\s*,\s*(from|exact|branch|revision)\s*:\s*"([^"]+)""#
        let regex = try NSRegularExpression(pattern: pattern)
        return regex.matches(in: manifest, range: NSRange(manifest.startIndex..., in: manifest)).map { match in
            func group(_ index: Int) -> String {
                let range = Range(match.range(at: index), in: manifest)!
                return String(manifest[range])
            }
            return DeclaredDependency(url: group(1), kind: group(2), requirement: group(3))
        }
    }

    private func resolvedPins() throws -> [Pin] {
        let data = try Data(contentsOf: packageRoot().appendingPathComponent("Package.resolved"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 2, "Package.resolved schema changed; update this test deliberately")
        let pins = try XCTUnwrap(object["pins"] as? [[String: Any]])
        return pins.map { pin in
            let state = pin["state"] as? [String: Any] ?? [:]
            return Pin(identity: pin["identity"] as? String ?? "",
                       location: pin["location"] as? String ?? "",
                       version: state["version"] as? String,
                       revision: state["revision"] as? String)
        }
    }

    func testEveryDependencyIsPinnedExactly() throws {
        let declared = try declaredDependencies()
        XCTAssertFalse(declared.isEmpty, "Expected at least one declared dependency")
        for dependency in declared {
            XCTAssertEqual(dependency.kind, "exact",
                           "\(dependency.identity) must use an exact requirement, not \(dependency.kind)")
        }
    }

    func testResolvedLockMatchesManifest() throws {
        let pins = try resolvedPins()
        for dependency in try declaredDependencies() {
            let matches = pins.filter { $0.identity == dependency.identity }
            XCTAssertEqual(matches.count, 1, "\(dependency.identity) must have exactly one resolved pin")
            guard let pin = matches.first else { continue }
            XCTAssertEqual(pin.normalizedURL, dependency.normalizedURL,
                           "\(dependency.identity) resolved from a different location")
            XCTAssertEqual(pin.version, dependency.requirement,
                           "\(dependency.identity) resolved to \(pin.version ?? "nil"), manifest pins \(dependency.requirement)")
        }
    }

    func testResolvedRevisionsAreImmutableAndUnique() throws {
        let pins = try resolvedPins()
        XCTAssertEqual(Set(pins.map(\.identity)).count, pins.count, "Duplicate identities in Package.resolved")
        for pin in pins {
            guard let revision = pin.revision else {
                XCTFail("\(pin.identity) has no resolved revision")
                continue
            }
            XCTAssertEqual(revision.count, 40, "\(pin.identity) revision must be a full commit hash")
            XCTAssertTrue(revision.allSatisfy { $0.isHexDigit }, "\(pin.identity) revision is not hexadecimal")
        }
    }
}
