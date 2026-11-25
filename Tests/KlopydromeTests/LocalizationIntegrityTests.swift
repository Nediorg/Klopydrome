import Foundation
import XCTest

final class LocalizationIntegrityTests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var enCatalogURL: URL {
        repoRoot.appendingPathComponent("Sources/Klopydrome/Resources/en.lproj/Localizable.strings")
    }

    private static var ruCatalogURL: URL {
        repoRoot.appendingPathComponent("Sources/Klopydrome/Resources/ru.lproj/Localizable.strings")
    }

    private func parseCatalog(at url: URL) throws -> (keys: [String], dict: [String: String]) {
        let content = try String(contentsOf: url, encoding: .utf8)
        let regex = try NSRegularExpression(
            pattern: #"^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;"#,
            options: [.anchorsMatchLines]
        )
        let nsRange = NSRange(content.startIndex..<content.endIndex, in: content)
        var keys: [String] = []
        var dict: [String: String] = [:]
        for match in regex.matches(in: content, range: nsRange) {
            guard let keyRange = Range(match.range(at: 1), in: content),
                  let valRange = Range(match.range(at: 2), in: content) else { continue }
            let key = String(content[keyRange])
            let value = String(content[valRange])
            keys.append(key)
            dict[key] = value
        }
        return (keys, dict)
    }

    private func containsCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x0400...0x04FF).contains(scalar.value)
        }
    }

    func testEnglishAndRussianCatalogsHaveExactParityAndNoDuplicates() throws {
        let en = try parseCatalog(at: Self.enCatalogURL)
        let ru = try parseCatalog(at: Self.ruCatalogURL)

        XCTAssertEqual(en.keys.count, Set(en.keys).count, "Duplicate keys in en.lproj")
        XCTAssertEqual(ru.keys.count, Set(ru.keys).count, "Duplicate keys in ru.lproj")
        XCTAssertEqual(Set(en.keys), Set(ru.keys), "Key mismatch between en.lproj and ru.lproj")
    }

    func testCatalogKeysAreEnglishCanonicalWithoutCyrillic() throws {
        let en = try parseCatalog(at: Self.enCatalogURL)
        let cyrillicKeys = en.keys.filter(containsCyrillic)
        XCTAssertTrue(cyrillicKeys.isEmpty, "Found Cyrillic localization keys: \(cyrillicKeys)")
    }

    func testAllSwiftLocalizedKeysExistInCatalog() throws {
        let en = try parseCatalog(at: Self.enCatalogURL)
        let knownKeys = Set(en.keys)
        let sourcesDir = Self.repoRoot.appendingPathComponent("Sources/Klopydrome")
        let enumerator = FileManager.default.enumerator(
            at: sourcesDir,
            includingPropertiesForKeys: nil
        )
        let localizedRegex = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)"\.localized"#)
        let helperRegex = try NSRegularExpression(pattern: #"L10n\.(?:text|format)\(\s*"((?:[^"\\]|\\.)*)""#)

        var missing: Set<String> = []
        var cyrillicInSwift: Set<String> = []

        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift" else { continue }
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            let range = NSRange(source.startIndex..<source.endIndex, in: source)

            for regex in [localizedRegex, helperRegex] {
                for match in regex.matches(in: source, range: range) {
                    guard let keyRange = Range(match.range(at: 1), in: source) else { continue }
                    let key = String(source[keyRange])
                    if key.contains(#"\("#) { continue }
                    if containsCyrillic(key) {
                        cyrillicInSwift.insert(key)
                    }
                    if !knownKeys.contains(key) {
                        missing.insert(key)
                    }
                }
            }
        }

        XCTAssertTrue(cyrillicInSwift.isEmpty, "Found Cyrillic keys in Swift: \(cyrillicInSwift.sorted())")
        XCTAssertTrue(missing.isEmpty, "Missing localization keys: \(missing.sorted())")
    }
}
