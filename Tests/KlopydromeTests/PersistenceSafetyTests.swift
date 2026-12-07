import XCTest
import NavidromeClient
@testable import Klopydrome

final class PersistenceSafetyTests: XCTestCase {
    func testCorruptOfflineMutationsFileIsQuarantinedInsteadOfDeleted() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuarantineMut-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("offline_mutations.json")
        try Data("{corrupt-json".utf8).write(to: url)

        let store = OfflineMutationStore(fileURL: url)
        let current = await store.currentMutations()
        XCTAssertTrue(current.isEmpty)

        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("offline_mutations.json.corrupt-") })
    }

    func testCorruptOfflineMigrationFileIsQuarantined() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuarantineMig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let songsURL = dir.appendingPathComponent("offline-songs.json")
        try Data("{bad".utf8).write(to: songsURL)

        let repo = try SwiftDataOfflineRepository.makeInMemory()
        await OfflineMigration.migrateIfNeeded(cacheRoot: dir, repository: repo)

        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("offline-songs.json.corrupt-") })
    }

    func testKeychainErrorFormatsOSStatusAccurately() {
        let err = KeychainStore.KeychainError(status: -25299)
        XCTAssertTrue(err.errorDescription?.contains("-25299") == true)
    }
}
