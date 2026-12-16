import Foundation
import NavidromeClient
import AppKit
import Observation
import os

let coverLogger = Logger(subsystem: "Klopydrome", category: "covers")

@MainActor
@Observable
final class CoverArtRefreshSignal {
    private(set) var token = 0

    func bump() {
        token &+= 1
    }
}

final class CoverArtStore: @unchecked Sendable {
    static let shared = CoverArtStore()

    @MainActor let refreshSignal = CoverArtRefreshSignal()

    struct ImageBox: @unchecked Sendable { let image: NSImage? }

    private final class InflightTask: @unchecked Sendable {
        let id: UUID
        let task: Task<FetchOutcome, Never>
        var subscriberCount: Int = 1
        init(id: UUID = UUID(), _ task: Task<FetchOutcome, Never>) {
            self.id = id
            self.task = task
        }
    }

    private static let maxConcurrentFetches = 6

    private static var memoryCacheCostLimit: Int {
        let mem = ProcessInfo.processInfo.physicalMemory
        return max(96 << 20, min(256 << 20, Int(mem / 64)))
    }
    private static let memoryCacheCountLimit = 1_000

    static let maxDecodedSide: CGFloat = 2048

    let memory = NSCache<NSString, NSImage>()
    private let cacheDelegate = CoverCacheEvictionDelegate()
    private var inflight: [String: InflightTask] = [:]
    let lock = NSLock()

    private var failedKeys: [String: Date] = [:]
    private static let failedTTL: TimeInterval = 600

    var cachedSizes: [String: Set<Int>] = [:]
    private var imageKeys: [ObjectIdentifier: (coverArt: String, size: Int)] = [:]

    let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    let gate = AsyncGate(capacity: CoverArtStore.maxConcurrentFetches)

    struct ConfigurationSnapshot: @unchecked Sendable {
        let client: SubsonicClient?
        let cache: CacheManager?
        let coverResolution: CoverResolution
        let adaptiveCellularDataEnabled: Bool
    }

    private var _client: SubsonicClient?
    private var _cache: CacheManager?
    private var _coverResolution: CoverResolution = .high
    private var _adaptiveCellularDataEnabled: Bool = true
    private var _isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var powerStateObserver: NSObjectProtocol?
    private var foregroundRefreshObserver: NSObjectProtocol?

    var client: SubsonicClient? {
        lock.withLock { _client }
    }

    var cache: CacheManager? {
        lock.withLock { _cache }
    }

    var coverResolution: CoverResolution {
        lock.withLock { _coverResolution }
    }

    var adaptiveCellularDataEnabled: Bool {
        lock.withLock { _adaptiveCellularDataEnabled }
    }

    func configurationSnapshot() -> ConfigurationSnapshot {
        lock.withLock {
            ConfigurationSnapshot(
                client: _client,
                cache: _cache,
                coverResolution: _coverResolution,
                adaptiveCellularDataEnabled: _adaptiveCellularDataEnabled
            )
        }
    }

    var effectiveCoverResolution: CoverResolution {
        let (isLowPower, adaptive, configured) = lock.withLock {
            (_isLowPowerModeEnabled, _adaptiveCellularDataEnabled, _coverResolution)
        }
        if isLowPower {
            return .low
        }
        if adaptive && NetworkMonitor.shared.isConstrainedOrExpensive {
            return .low
        }
        return configured
    }

    private init() {
        memory.totalCostLimit = Self.memoryCacheCostLimit
        memory.countLimit = Self.memoryCacheCountLimit
        cacheDelegate.onEvict = { [weak self] image in
            self?.handleMemoryEviction(image)
        }
        memory.delegate = cacheDelegate
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            let enabled = ProcessInfo.processInfo.isLowPowerModeEnabled
            self?.lock.withLock { self?._isLowPowerModeEnabled = enabled }
        }
        foregroundRefreshObserver = NotificationCenter.default.addObserver(
            forName: .foregroundRefreshRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSignal.bump()
            }
        }
    }

    func configure(
        client: SubsonicClient?,
        cache: CacheManager?,
        coverResolution: CoverResolution? = nil,
        adaptiveCellularDataEnabled: Bool? = nil
    ) {
        let (toCancel, shouldClearMemory, shouldNotify, shouldBumpRefresh): ([InflightTask]?, Bool, Bool, Bool) = lock.withLock {
            let identityChanged = _client !== client
            let clientBecameAvailable = _client == nil && client != nil
            let resolutionChanged = coverResolution != nil && coverResolution != _coverResolution
            _client = client
            _cache = cache
            if let coverResolution {
                _coverResolution = coverResolution
            }
            if let adaptiveCellularDataEnabled {
                _adaptiveCellularDataEnabled = adaptiveCellularDataEnabled
            }
            guard identityChanged || resolutionChanged else { return (nil, false, false, false) }
            failedKeys.removeAll()
            cachedSizes.removeAll()
            imageKeys.removeAll()
            let holders = Array(inflight.values)
            inflight.removeAll()
            return (holders, !clientBecameAvailable || resolutionChanged, identityChanged, resolutionChanged)
        }
        if shouldClearMemory {
            memory.removeAllObjects()
            Self.clearTempCovers()
        }
        if let toCancel {
            for holder in toCancel { holder.task.cancel() }
        }
        if shouldBumpRefresh {
            Task { @MainActor in
                self.refreshSignal.bump()
            }
        }
        if shouldNotify {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .foregroundRefreshRequested, object: nil)
            }
        }
    }

    func clearMemoryCache() {
        lock.withLock {
            failedKeys.removeAll()
            cachedSizes.removeAll()
            imageKeys.removeAll()
        }
        memory.removeAllObjects()
        Self.clearTempCovers()
    }

    func image(coverArt: String?, size: Int) async -> ImageBox {
        guard let coverArt, !coverArt.isEmpty else { return ImageBox(image: nil) }
        let requested = effectiveCoverResolution.requestedSize(forDisplayPixels: size)
        let key = "\(coverArt)-\(requested.map(String.init) ?? "orig")"
        coverLogger.debug(
            "request coverArt=\(coverArt, privacy: .private) size=\(size) requested=\(requested.map(String.init) ?? "orig", privacy: .private) key=\(key, privacy: .private)"
        )
        if let exact = memory.object(forKey: key as NSString) {
            return ImageBox(image: exact)
        }
        if let fallback = largerCachedImage(for: coverArt, requested: requested) {
            coverLogger.debug(
                "fallback hit for \(coverArt, privacy: .private) \(requested.map(String.init) ?? "orig", privacy: .private) -> larger"
            )
            return ImageBox(image: fallback)
        }
        let storedSize = requested ?? 0
        let result = await load(key: key, coverMetadata: (coverArt, storedSize)) { [weak self] in
            guard let self else { return .transient }
            return await self.resolveCover(coverArt: coverArt, size: requested)
        }
        if result.image != nil {
            coverLogger.debug("loaded coverArt=\(coverArt, privacy: .private) key=\(key, privacy: .private)")
        } else {
            coverLogger.debug("miss coverArt=\(coverArt, privacy: .private) key=\(key, privacy: .private)")
        }
        return result
    }

    func cachedArtistImage(artistURL: String?, size: Int) -> NSImage? {
        guard let artistURL, !artistURL.isEmpty else { return nil }
        let key = "artist-\(artistURL)-\(size)"
        return memory.object(forKey: key as NSString)
    }

    func image(artistURL: String?, size: Int) async -> ImageBox {
        guard let artistURL, !artistURL.isEmpty else { return ImageBox(image: nil) }
        let key = "artist-\(artistURL)-\(size)"
        return await load(key: key) { [weak self] in
            guard let self else { return .transient }
            return await self.resolveArtist(artistURL: artistURL, size: size)
        }
    }

    func invalidateFailedKeys() {
        lock.withLock { failedKeys.removeAll() }
    }

    enum FetchOutcome {
        case image(NSImage)
        case transient
        case dead
    }

    private func load(
        key: String,
        coverMetadata: (coverArt: String, size: Int)? = nil,
        loader: @escaping @Sendable () async -> FetchOutcome
    ) async -> ImageBox {
        let isFailed = lock.withLock { () -> Bool in
            guard let date = failedKeys[key] else { return false }
            if Date().timeIntervalSince(date) < Self.failedTTL { return true }
            failedKeys.removeValue(forKey: key)
            return false
        }
        if isFailed {
            coverLogger.debug("blocked by failedKeys key=\(key, privacy: .private)")
            return ImageBox(image: nil)
        }
        if let image = memory.object(forKey: key as NSString) {
            coverLogger.debug("memory hit key=\(key, privacy: .private)")
            return ImageBox(image: image)
        }

        let decision: (isNew: Bool, holder: InflightTask) = lock.withLock {
            if let existing = inflight[key] {
                existing.subscriberCount += 1
                return (false, existing)
            }
            let taskID = UUID()
            let task = Task<FetchOutcome, Never> { [weak self] in
                let outcome = await loader()
                self?.retireIfCurrent(
                    key: key,
                    taskID: taskID,
                    coverMetadata: coverMetadata,
                    outcome: outcome
                )
                return outcome
            }
            let holder = InflightTask(id: taskID, task)
            inflight[key] = holder
            return (true, holder)
        }

        let outcome = await withTaskCancellationHandler {
            await decision.holder.task.value
        } onCancel: { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                decision.holder.subscriberCount -= 1
                if decision.holder.subscriberCount <= 0 {
                    decision.holder.task.cancel()
                    if self.inflight[key]?.id == decision.holder.id {
                        self.inflight.removeValue(forKey: key)
                    }
                }
            }
        }
        if case .image(let image) = outcome { return ImageBox(image: image) }
        return ImageBox(image: nil)
    }

    private func retireIfCurrent(
        key: String,
        taskID: UUID,
        coverMetadata: (coverArt: String, size: Int)?,
        outcome: FetchOutcome
    ) {
        let isCurrent = lock.withLock { () -> Bool in
            guard inflight[key]?.id == taskID else { return false }
            inflight.removeValue(forKey: key)
            return true
        }
        guard isCurrent else { return }
        switch outcome {
        case .image(let image):
            if let meta = coverMetadata {
                lock.withLock {
                    _ = cachedSizes[meta.coverArt, default: []].insert(meta.size)
                    imageKeys[ObjectIdentifier(image)] = (meta.coverArt, meta.size)
                }
            }
            memory.setObject(image, forKey: key as NSString, cost: Self.cost(of: image))
        case .dead:
            lock.withLock {
                failedKeys[key] = Date()
                guard failedKeys.count > 512,
                      let oldest = failedKeys.min(by: { $0.value < $1.value })?.key else { return }
                failedKeys.removeValue(forKey: oldest)
            }
        case .transient:
            break
        }
    }
}

private extension CoverArtStore {
    static func cost(of image: NSImage) -> Int {
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            return rep.pixelsWide * rep.pixelsHigh * 4
        }
        let width = max(1, Int(image.size.width.rounded()))
        let height = max(1, Int(image.size.height.rounded()))
        return width * height * 4
    }
}

extension CoverArtStore {
    func cachedImage(coverArt: String?, size: Int) -> NSImage? {
        guard let coverArt, !coverArt.isEmpty else { return nil }
        let requested = effectiveCoverResolution.requestedSize(forDisplayPixels: size)
        let key = "\(coverArt)-\(requested.map(String.init) ?? "orig")"
        if let exact = memory.object(forKey: key as NSString) {
            return exact
        }
        guard let fallback = largerCachedImage(for: coverArt, requested: requested) else { return nil }
        return fallback
    }
}

private extension CoverArtStore {
    func handleMemoryEviction(_ image: NSImage) {
        let id = ObjectIdentifier(image)
        lock.withLock {
            guard let entry = imageKeys.removeValue(forKey: id) else { return }
            cachedSizes[entry.coverArt]?.remove(entry.size)
            if cachedSizes[entry.coverArt]?.isEmpty == true {
                cachedSizes.removeValue(forKey: entry.coverArt)
            }
        }
    }
}

extension CoverArtStore {
    func largerCachedImage(for coverArt: String, requested: Int?) -> NSImage? {
        guard let requested else { return nil }
        let sizes = lock.withLock { cachedSizes[coverArt] }
        guard let sizes, !sizes.isEmpty else { return nil }
        let candidates = sizes.filter { $0 == 0 || $0 > requested }.sorted { lhs, rhs in
            if lhs == 0 { return false }
            if rhs == 0 { return true }
            return lhs < rhs
        }
        var evicted: [Int] = []
        var found: NSImage?
        for size in candidates {
            let key = "\(coverArt)-\(size == 0 ? "orig" : String(size))"
            if let img = memory.object(forKey: key as NSString) {
                found = img
                break
            }
            evicted.append(size)
        }
        if !evicted.isEmpty {
            lock.withLock {
                for size in evicted {
                    cachedSizes[coverArt]?.remove(size)
                }
                if cachedSizes[coverArt]?.isEmpty == true {
                    cachedSizes.removeValue(forKey: coverArt)
                }
            }
        }
        return found
    }
}

private final class CoverCacheEvictionDelegate: NSObject, NSCacheDelegate {
    var onEvict: ((NSImage) -> Void)?

    func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) {
        guard let image = obj as? NSImage else { return }
        onEvict?(image)
    }
}
