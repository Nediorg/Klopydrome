import Foundation
import SwiftData
import NavidromeClient

extension SwiftDataOfflineRepository {
    public static func serverDirectory(forServer host: String, create: Bool = false) -> URL {
        let safeHost = host.isEmpty ? "default" : CacheManager.sanitizeServerDirectoryName(host)
        let appSupport = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: create
        ))?.appendingPathComponent("Klopydrome", isDirectory: true)
        let base = appSupport ?? FileManager.default.temporaryDirectory
        let serverDir = base.appendingPathComponent(safeHost, isDirectory: true)
        if create {
            try? FileManager.default.createDirectory(at: serverDir, withIntermediateDirectories: true)
        }
        return serverDir
    }

    public static func storeURL(forServer host: String) -> URL {
        let serverDir = serverDirectory(forServer: host, create: true)
        return serverDir.appendingPathComponent("OfflineLibrary.store")
    }

    private static let transientSQLiteCodes: Set<Int> = [3, 5, 6, 8, 13, 14]
    private static let transientPOSIXCodes: Set<Int32> = [
        EBUSY, EAGAIN, ENOSPC, EACCES, EPERM, EROFS, EMFILE, ENFILE
    ]

    private static func isLikelyStoreCorruption(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain, transientPOSIXCodes.contains(Int32(nsError.code)) {
            return false
        }
        if nsError.domain == "NSSQLiteErrorDomain", transientSQLiteCodes.contains(nsError.code) {
            return false
        }
        if let sqliteCode = nsError.userInfo["NSSQLiteErrorDomain"] as? Int,
           transientSQLiteCodes.contains(sqliteCode) {
            return false
        }
        if nsError.domain == NSCocoaErrorDomain,
           [NSFileWriteOutOfSpaceError, NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(nsError.code) {
            return false
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error,
           !isLikelyStoreCorruption(underlying) {
            return false
        }
        if let multiple = nsError.userInfo[NSMultipleUnderlyingErrorsKey] as? [Error],
           multiple.contains(where: { !isLikelyStoreCorruption($0) }) {
            return false
        }
        let desc = String(describing: error).lowercased()
        if desc.contains("sqlite_busy") || desc.contains("database is locked") || desc.contains("no space left") {
            return false
        }
        return true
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

    private static var offlineSchema: Schema {
        Schema([
            OfflineArtist.self,
            OfflineAlbum.self,
            OfflineTrack.self,
            OfflinePlaylist.self,
            OfflinePlaylistEntry.self
        ])
    }

    public static func makeDefault(serverHost: String) throws -> SwiftDataOfflineRepository {
        let schema = offlineSchema
        let storeLocation = storeURL(forServer: serverHost)
        let config = ModelConfiguration(schema: schema, url: storeLocation)
        do {
            let container = try ModelContainer(for: schema, configurations: [config])
            return SwiftDataOfflineRepository(modelContainer: container)
        } catch {
            guard isLikelyStoreCorruption(error) else {
                throw error
            }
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
        let schema = offlineSchema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])
        return SwiftDataOfflineRepository(modelContainer: container)
    }
}
