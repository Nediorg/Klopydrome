import Foundation
import CryptoKit

public enum CacheKind: String, CaseIterable, Sendable {
    case covers
    case streams
    case metadata
}

public struct CacheLimits: Codable, Equatable, Sendable {
    public var maxTotalBytes: Int
    public var maxCoversBytes: Int
    public var maxStreamsBytes: Int
    public var maxMetadataBytes: Int

    public init(maxTotalBytes: Int = Self.default.maxTotalBytes,
                maxCoversBytes: Int = Self.default.maxCoversBytes,
                maxStreamsBytes: Int = Self.default.maxStreamsBytes,
                maxMetadataBytes: Int = Self.default.maxMetadataBytes) {
        self.maxTotalBytes = maxTotalBytes
        self.maxCoversBytes = maxCoversBytes
        self.maxStreamsBytes = maxStreamsBytes
        self.maxMetadataBytes = maxMetadataBytes
    }

    public static let `default` = CacheLimits(
        maxTotalBytes: 4 * 1024 * 1024 * 1024,
        maxCoversBytes: 512 * 1024 * 1024,
        maxStreamsBytes: 2 * 1024 * 1024 * 1024,
        maxMetadataBytes: 64 * 1024 * 1024
    )
}

public actor CacheManager {
    public let rootURL: URL
    private var _limits: CacheLimits

    let fileManager = FileManager.default
    var kindTotals: [CacheKind: Int] = [:]
    var totalsGeneration = 0
    var totalsLoaded = false
    var totalsTask: Task<Void, Never>?
    var protectedStreamsBytes = 0
    var streamsProtectedOnly = false
    var totalProtectedOnly = false
    var onStreamsEvicted: (@Sendable ([String]) -> Void)?

    private var discographyByArtist: [String: [SubsonicSong]] = [:]
    private var discographyArtistOrder: [String] = []
    private let maxDiscographyArtists = 25

    static let maxFilenameUTF8Bytes = 255
    static let allowedSanitizeScalars = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-_."))

    public init(rootURL: URL? = nil, limits: CacheLimits = .default) {
        let base = rootURL
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("NavidromeSwift", isDirectory: true)
        self.rootURL = base
        self._limits = limits
        for kind in CacheKind.allCases {
            try? FileManager.default.createDirectory(at: directory(for: kind),
                                                     withIntermediateDirectories: true)
        }
    }

    public var limits: CacheLimits {
        get { _limits }
        set { _limits = newValue }
    }

    public func setLimits(_ newLimits: CacheLimits) async {
        _limits = newLimits
        streamsProtectedOnly = false
        totalProtectedOnly = false
        await evictIfNeeded()
    }

    var protectedKeys: Set<String> = []

    public func setOnStreamsEvicted(_ handler: (@Sendable ([String]) -> Void)?) {
        onStreamsEvicted = handler
    }

    public func setProtectedKeys(_ keys: Set<String>) {
        self.protectedKeys = Set(keys.map { sanitize($0) })
        recomputeProtectedStreamsBytes()
        streamsProtectedOnly = false
        totalProtectedOnly = false
    }

    public func addProtectedKeys(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        var addedAny = false
        for key in keys where protectedKeys.insert(sanitize(key)).inserted {
            addedAny = true
        }
        guard addedAny else { return }
        recomputeProtectedStreamsBytes()
        streamsProtectedOnly = false
        totalProtectedOnly = false
    }

    public nonisolated static func root(forServer host: String) -> URL {
        let safeHost = sanitizeServerDirectoryName(host)
        let caches = (try? FileManager.default.url(for: .cachesDirectory,
                                                    in: .userDomainMask,
                                                    appropriateFor: nil,
                                                    create: true))?
            .appendingPathComponent("NavidromeSwift", isDirectory: true)
        let base = caches ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent(safeHost, isDirectory: true)
    }

    public nonisolated static func sanitizeServerDirectoryName(_ host: String) -> String {
        let preNormalized = host
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        let sanitized = sanitizeKey(preNormalized)
        if sanitized.isEmpty || sanitized == "." || sanitized == ".." {
            return "server-\(sha256(host).prefix(8))"
        }
        return sanitized
    }

    public nonisolated func directory(for kind: CacheKind) -> URL {
        rootURL.appendingPathComponent(kind.rawValue, isDirectory: true)
    }

    public nonisolated func fileURL(for kind: CacheKind, key: String) -> URL {
        directory(for: kind).appendingPathComponent(sanitize(key))
    }

    public nonisolated static func coverKey(coverArt: String, size: Int) -> String {
        "\(coverArt)-\(size).img"
    }

    public nonisolated static func streamKey(songId: String, suffix: String) -> String {
        "\(songId).\(suffix)"
    }

    public nonisolated static func metadataKey(endpoint: String, params: [URLQueryItem]) -> String {
        let seed = params
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value ?? "")" }
            .joined(separator: "&")
        return "\(endpoint)#\(Self.sha256(seed).prefix(16))"
    }

    nonisolated static func sha256(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public nonisolated static func isSafeRawKey(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        var previousWasDot = false
        for scalar in key.unicodeScalars {
            guard allowedSanitizeScalars.contains(scalar) else { return false }
            if scalar == "." {
                if previousWasDot { return false }
                previousWasDot = true
            } else {
                previousWasDot = false
            }
        }
        return key.unicodeScalars.first != "." && key.unicodeScalars.last != "."
    }

    private nonisolated func sanitize(_ key: String) -> String {
        Self.sanitizeKey(key)
    }

    public func firstExistingData(for kind: CacheKind, keys: [String]) async -> (key: String, data: Data)? {
        for key in keys {
            let url = fileURL(for: kind, key: key)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            if let data = try? Data(contentsOf: url) {
                return (key, data)
            }
        }
        return nil
    }

    public func fileKeys(for kind: CacheKind) -> [String] {
        let dir = directory(for: kind)
        return (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
    }

    public func hasFile(for kind: CacheKind, key: String) async -> Bool {
        fileManager.fileExists(atPath: fileURL(for: kind, key: key).path)
    }

    public func readData(for kind: CacheKind, key: String) async -> Data? {
        let url = fileURL(for: kind, key: key)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        if kind == .streams {
            try? fileManager.setAttributes([.modificationDate: Date()],
                                           ofItemAtPath: url.path)
        }
        return try? Data(contentsOf: url)
    }

    private func ensureDirectory(for kind: CacheKind) {
        let dir = directory(for: kind)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    @discardableResult
    public func write(data: Data, to kind: CacheKind, key: String) async throws -> URL {
        ensureDirectory(for: kind)
        let url = fileURL(for: kind, key: key)
        let oldSize = fileManager.fileExists(atPath: url.path) ? fileSize(url) : 0
        try data.write(to: url, options: .atomic)
        let delta = data.count - oldSize
        addBytes(delta, to: kind)
        if kind == .streams && protectedKeys.contains(url.lastPathComponent) {
            protectedStreamsBytes = max(0, protectedStreamsBytes + delta)
        }
        resetProtectedOnlyFlags(for: kind)
        await evictIfNeeded(excluding: (kind, url.lastPathComponent))
        return url
    }

    @discardableResult
    public func moveFile(from source: URL, to kind: CacheKind, key: String) async throws -> URL {
        ensureDirectory(for: kind)
        let url = fileURL(for: kind, key: key)
        let oldSize = fileManager.fileExists(atPath: url.path) ? fileSize(url) : 0
        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: source)
        } else {
            try fileManager.moveItem(at: source, to: url)
        }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        let delta = fileSize(url) - oldSize
        addBytes(delta, to: kind)
        if kind == .streams && protectedKeys.contains(url.lastPathComponent) {
            protectedStreamsBytes = max(0, protectedStreamsBytes + delta)
        }
        resetProtectedOnlyFlags(for: kind)
        await evictIfNeeded(excluding: (kind, url.lastPathComponent))
        return url
    }

    public func removeFile(for kind: CacheKind, key: String) {
        let url = fileURL(for: kind, key: key)
        let size = fileSize(url)
        if (try? fileManager.removeItem(at: url)) != nil {
            addBytes(-size, to: kind)
            if kind == .streams && protectedKeys.contains(url.lastPathComponent) {
                protectedStreamsBytes = max(0, protectedStreamsBytes - size)
            }
            resetProtectedOnlyFlags(for: kind)
        }
    }

    private func resetProtectedOnlyFlags(for kind: CacheKind) {
        if kind == .streams {
            streamsProtectedOnly = false
        }
        totalProtectedOnly = false
    }

    public func clear() async {
        for kind in CacheKind.allCases {
            await clear(kind: kind)
        }
        clearInMemoryCaches()
    }

    public func clearInMemoryCaches() {
        discographyByArtist = [:]
        discographyArtistOrder = []
    }

    public func clear(kind: CacheKind, preservingProtected: Bool = false) async {
        let dir = directory(for: kind)
        guard let files = try? fileManager.contentsOfDirectory(atPath: dir.path) else { return }
        var remainingBytes = 0
        for file in files {
            let path = dir.appendingPathComponent(file).path
            if preservingProtected, kind == .streams, protectedKeys.contains(file) {
                let size = (try? fileManager.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
                remainingBytes += size
                continue
            }
            try? fileManager.removeItem(atPath: path)
        }
        kindTotals[kind] = remainingBytes
        if kind == .streams {
            protectedStreamsBytes = preservingProtected ? remainingBytes : 0
        }
        if !totalsLoaded {
            totalsGeneration &+= 1
        }
        resetProtectedOnlyFlags(for: kind)
    }

    public func cachedDiscography(for artistId: String) async -> [SubsonicSong]? {
        discographyByArtist[artistId]
    }

    public func cacheDiscography(_ songs: [SubsonicSong], for artistId: String) async {
        discographyByArtist[artistId] = songs
        if let idx = discographyArtistOrder.firstIndex(of: artistId) {
            discographyArtistOrder.remove(at: idx)
        }
        discographyArtistOrder.append(artistId)
        while discographyArtistOrder.count > maxDiscographyArtists {
            let evicted = discographyArtistOrder.removeFirst()
            discographyByArtist.removeValue(forKey: evicted)
        }
    }

    func totalBytes() -> Int {
        CacheKind.allCases.reduce(0) { $0 + (kindTotals[$1] ?? 0) }
    }

    public func totalBytesAsync() async -> Int {
        await ensureTotals()
        return totalBytes()
    }

    private func bytes(for kind: CacheKind) -> Int {
        kindTotals[kind] ?? 0
    }

    public func bytesAsync(for kind: CacheKind) async -> Int {
        await ensureTotals()
        return bytes(for: kind)
    }

    nonisolated static func scanStoreBytes(in directory: URL) -> Int {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
        ) else { return 0 }
        let entries = urls.compactMap { url -> Int? in
            guard let values = try? url.resourceValues(forKeys: [
                .contentModificationDateKey, .isRegularFileKey, .fileSizeKey
            ]), values.isRegularFile == true else { return nil }
            return values.fileSize
        }
        return entries.reduce(0, +)
    }

    private func addBytes(_ delta: Int, to kind: CacheKind) {
        if totalsLoaded {
            kindTotals[kind, default: 0] = max(0, (kindTotals[kind, default: 0]) + delta)
        } else {
            totalsGeneration &+= 1
        }
    }

    func recomputeProtectedStreamsBytes() {
        guard !protectedKeys.isEmpty else {
            protectedStreamsBytes = 0
            return
        }
        let dir = directory(for: .streams)
        var sum = 0
        for key in protectedKeys {
            let url = dir.appendingPathComponent(key)
            if fileManager.fileExists(atPath: url.path) {
                sum += fileSize(url)
            }
        }
        protectedStreamsBytes = sum
    }
}
