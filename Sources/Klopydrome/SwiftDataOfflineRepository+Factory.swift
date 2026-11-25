import Foundation
import SwiftData
import NavidromeClient

extension SwiftDataOfflineRepository {
    public static func serverDirectory(forServer host: String, create: Bool = false) -> URL {
        let safeHost = host
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-")
        let appSupport = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: create
        ))?.appendingPathComponent("Klopydrome", isDirectory: true)
        let base = appSupport ?? FileManager.default.temporaryDirectory
        let serverDir = base.appendingPathComponent(safeHost.isEmpty ? "default" : safeHost, isDirectory: true)
        if create {
            try? FileManager.default.createDirectory(at: serverDir, withIntermediateDirectories: true)
        }
        return serverDir
    }

    public static func storeURL(forServer host: String) -> URL {
        let serverDir = serverDirectory(forServer: host, create: true)
        return serverDir.appendingPathComponent("OfflineLibrary.store")
    }

    private static func quarantineStoreFiles(at url: URL) {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: url.path + suffix)
            guard fm.fileExists(atPath: source.path) else { continue }
            let quarantined = URL(fileURLWithPath: "\(url.path).corrupt-\(stamp)\(suffix)")
            try? fm.moveItem(at: source, to: quarantined)
        }
    }

    public static func makeDefault(serverHost: String) throws -> SwiftDataOfflineRepository {
        let schema = Schema([
            OfflineArtist.self,
            OfflineAlbum.self,
            OfflineTrack.self,
            OfflinePlaylist.self,
            OfflinePlaylistEntry.self
        ])
        let storeLocation = storeURL(forServer: serverHost)
        let config = ModelConfiguration(schema: schema, url: storeLocation)
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            return SwiftDataOfflineRepository(modelContainer: container)
        } catch {
            quarantineStoreFiles(at: storeLocation)
            let container = try ModelContainer(for: schema, configurations: [config])
            return SwiftDataOfflineRepository(modelContainer: container)
        }
    }

    public static func makeDefaultAsync(serverHost: String) async throws -> SwiftDataOfflineRepository {
        try await Task.detached(priority: .utility) {
            try makeDefault(serverHost: serverHost)
        }.value
    }

    public static func makeInMemoryAsync() async throws -> SwiftDataOfflineRepository {
        try await Task.detached(priority: .utility) {
            try makeInMemory()
        }.value
    }

    public static func makeInMemory() throws -> SwiftDataOfflineRepository {
        let schema = Schema([
            OfflineArtist.self,
            OfflineAlbum.self,
            OfflineTrack.self,
            OfflinePlaylist.self,
            OfflinePlaylistEntry.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        return SwiftDataOfflineRepository(modelContainer: container)
    }
}
