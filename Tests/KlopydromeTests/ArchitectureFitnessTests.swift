import Foundation
import XCTest

final class ArchitectureFitnessTests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var appSourcesURL: URL {
        repoRoot.appendingPathComponent("Sources/Klopydrome")
    }

    private static var clientSourcesURL: URL {
        repoRoot.appendingPathComponent("Sources/NavidromeClient")
    }

    private static var testsRootURL: URL {
        repoRoot.appendingPathComponent("Tests")
    }

    private func swiftFiles(under directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: nil
        ) else { return [] }
        var files: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            if url.pathExtension == "swift" {
                files.append(url)
            }
        }
        return files
    }

    func testNoSwiftFilesInAppTargetRoot() throws {
        let rootItems = try FileManager.default.contentsOfDirectory(
            at: Self.appSourcesURL,
            includingPropertiesForKeys: nil
        )
        let rootSwiftFiles = rootItems
            .filter { $0.pathExtension == "swift" }
            .map(\.lastPathComponent)
        XCTAssertTrue(
            rootSwiftFiles.isEmpty,
            "Swift files must live in a domain folder, not app root: \(rootSwiftFiles)"
        )

        let baseDepth = Self.appSourcesURL.pathComponents.count
        let nestedTooDeep = swiftFiles(under: Self.appSourcesURL)
            .filter { $0.pathComponents.count != baseDepth + 2 }
            .map(\.lastPathComponent)
        XCTAssertTrue(
            nestedTooDeep.isEmpty,
            "Swift files must stay at exactly one domain folder level: \(nestedTooDeep)"
        )
    }

    func testNavidromeClientHasNoUIFrameworkImports() throws {
        var offenders: [String] = []
        for file in swiftFiles(under: Self.clientSourcesURL) {
            let source = try String(contentsOf: file, encoding: .utf8)
            if source.contains("import SwiftUI") || source.contains("import AppKit") {
                offenders.append(file.lastPathComponent)
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "NavidromeClient must remain decoupled from UI frameworks: \(offenders)"
        )
    }

    func testMenusFolderContainsNoDomainExtensions() throws {
        let menusDir = Self.appSourcesURL.appendingPathComponent("Menus")
        let forbidden = ["extension AppState", "extension PlaylistDetail", "extension PlaylistSummary"]
        var offenders: [String] = []
        for file in swiftFiles(under: menusDir) {
            let source = try String(contentsOf: file, encoding: .utf8)
            if forbidden.contains(where: { source.contains($0) }) {
                offenders.append(file.lastPathComponent)
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "Domain extensions must not be hidden inside Menus/: \(offenders)"
        )
    }

    func testNoDetailNavigationStackOutsideModals() throws {
        let folders = ["Library", "Playlists"]
        var offenders: [String] = []
        for folder in folders {
            let dir = Self.appSourcesURL.appendingPathComponent(folder)
            for file in swiftFiles(under: dir) {
                let name = file.lastPathComponent
                if name.hasSuffix("Sheet.swift") || name.hasSuffix("Modal.swift") {
                    continue
                }
                let source = try String(contentsOf: file, encoding: .utf8)
                if source.contains("NavigationStack") {
                    offenders.append("\(folder)/\(name)")
                }
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "Detail views must use app.nav.history instead of NavigationStack: \(offenders)"
        )
    }

    func testNoEnumeratedArrayForEachInViews() throws {
        let regex = try NSRegularExpression(pattern: #"ForEach\(\s*Array\([^)]+\.enumerated\(\)\)"#)
        var offenders: [String] = []
        for file in swiftFiles(under: Self.appSourcesURL) {
            let source = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(source.startIndex..<source.endIndex, in: source)
            if regex.firstMatch(in: source, range: range) != nil {
                offenders.append(file.lastPathComponent)
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "Avoid enumerated Array inside ForEach in views: \(offenders)"
        )
    }

    func testTestsAreHeadlessCISafe() throws {
        let forbiddenTokens = [
            "/" + "Users/",
            "makeKey" + "AndOrderFront",
            "order" + "Front(",
            "orderFront" + "Regardless",
            "run" + "Modal(",
            "SecItem" + "Add",
            "NSApp." + "activate"
        ]
        var offenders: [String] = []
        for file in swiftFiles(under: Self.testsRootURL) {
            let source = try String(contentsOf: file, encoding: .utf8)
            for token in forbiddenTokens where source.contains(token) {
                offenders.append("\(file.lastPathComponent): \(token)")
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "Tests must remain headless-CI safe: \(offenders)"
        )
    }
}
