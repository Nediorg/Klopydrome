import Foundation
import AppKit
import NavidromeClient

extension CoverArtStore {
    func anyCachedImage(coverArt: String?, preferredDisplayPixels: Int? = nil) -> NSImage? {
        guard let coverArt, !coverArt.isEmpty else { return nil }
        if let preferredDisplayPixels,
           let exact = cachedImage(coverArt: coverArt, size: preferredDisplayPixels) {
            return exact
        }
        let sizes = lock.withLock { cachedSizes[coverArt] }
        guard let sizes, !sizes.isEmpty else { return nil }
        if sizes.contains(0), let img = memory.object(forKey: "\(coverArt)-orig" as NSString) {
            return img
        }
        for size in sizes.sorted(by: >) {
            let key = "\(coverArt)-\(size == 0 ? "orig" : String(size))"
            if let img = memory.object(forKey: key as NSString) {
                return img
            }
        }
        return nil
    }

    static let tempCoversDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("KlopydromeCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func clearTempCovers() {
        let dir = tempCoversDirectory
        let cutoff = Date()
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey]
            ) else { return }
            for item in items {
                let mdate = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if mdate <= cutoff {
                    try? fm.removeItem(at: item)
                }
            }
        }
    }

    static let quickLookCandidateSizes = [1000, 720, 1200, 2048, 0, 750, 500, 480, 360, 240, 200, 160, 80]
    private static let maxTempCoverFiles = 20

    private static func imageExtension(forFileAt url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let header = try? handle.read(upToCount: 12),
              header.count >= 4 else {
            return "jpg"
        }
        if header.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if header.count >= 12,
           header[0] == 0x52, header[1] == 0x49, header[2] == 0x46, header[3] == 0x46,
           header[8] == 0x57, header[9] == 0x45, header[10] == 0x42, header[11] == 0x50 {
            return "webp"
        }
        if header.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
        return "jpg"
    }

    private static func safeQuickLookFilename(coverArt: String, full: Bool, ext: String = "jpg") -> String {
        let key = CacheManager.coverKey(coverArt: coverArt, size: full ? 0 : 1000)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = String(key.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let trimmed = String(sanitized.prefix(120))
        return full ? "cover-\(trimmed)-full.\(ext)" : "cover-\(trimmed).\(ext)"
    }

    func cachedQuickLookFileURL(coverArt: String?, displayPixels: Int = 1000) -> URL? {
        guard let coverArt, !coverArt.isEmpty else { return nil }
        let activeCache = cache

        for ext in ["jpg", "png", "webp", "gif"] {
            let candidateURL = Self.tempCoversDirectory.appendingPathComponent(
                Self.safeQuickLookFilename(coverArt: coverArt, full: false, ext: ext)
            )
            if let values = try? candidateURL.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey]) {
                if values.isSymbolicLink == true {
                    try? FileManager.default.removeItem(at: candidateURL)
                } else if let size = values.fileSize, size > 0 {
                    return candidateURL
                }
            }
        }

        if let activeCache {
            for candidate in Self.quickLookCandidateSizes {
                let key = CacheManager.coverKey(coverArt: coverArt, size: candidate)
                let sourceURL = activeCache.fileURL(for: .covers, key: key)
                if FileManager.default.fileExists(atPath: sourceURL.path),
                   let size = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize), size > 0 {
                    let ext = Self.imageExtension(forFileAt: sourceURL)
                    let targetURL = Self.tempCoversDirectory.appendingPathComponent(
                        Self.safeQuickLookFilename(coverArt: coverArt, full: false, ext: ext)
                    )
                    if copyToTemp(from: sourceURL, to: targetURL) {
                        Self.scheduleTempCoverPrune(keeping: targetURL)
                        return targetURL
                    }
                }
            }
        }

        if let image = anyCachedImage(coverArt: coverArt, preferredDisplayPixels: displayPixels),
           let jpegData = Self.encodeJPEG(image: image) {
            let targetURL = Self.tempCoversDirectory.appendingPathComponent(
                Self.safeQuickLookFilename(coverArt: coverArt, full: false, ext: "jpg")
            )
            try? jpegData.write(to: targetURL, options: .atomic)
            Self.scheduleTempCoverPrune(keeping: targetURL)
            return targetURL
        }

        return nil
    }

    func quickLookFileURL(coverArt: String?, displayPixels: Int) async -> URL? {
        guard let coverArt, !coverArt.isEmpty else { return nil }

        let existing = await Task.detached(priority: .userInitiated) { [weak self] in
            self?.cachedQuickLookFileURL(coverArt: coverArt, displayPixels: displayPixels)
        }.value
        if let existing {
            return existing
        }

        return await optimizedCoverFileURL(coverArt: coverArt, displayPixels: displayPixels)
    }

    func fullCoverFileURL(coverArt: String?) async -> URL? {
        guard let coverArt, !coverArt.isEmpty, let activeCache = cache else { return nil }
        let fullKey = CacheManager.coverKey(coverArt: coverArt, size: 0)
        let sourceURL = activeCache.fileURL(for: .covers, key: fullKey)

        let copiedExisting = await Task.detached(priority: .utility) { [weak self] () -> URL? in
            guard let self,
                  FileManager.default.fileExists(atPath: sourceURL.path),
                  let size = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize),
                  size > 0 else {
                return nil
            }
            let ext = Self.imageExtension(forFileAt: sourceURL)
            let targetURL = Self.tempCoversDirectory.appendingPathComponent(
                Self.safeQuickLookFilename(coverArt: coverArt, full: true, ext: ext)
            )
            guard self.copyToTemp(from: sourceURL, to: targetURL) else { return nil }
            Self.pruneTempCoversIfNeeded(keeping: targetURL)
            return targetURL
        }.value
        if let copiedExisting {
            return copiedExisting
        }

        let outcome = await resolveCover(coverArt: coverArt, size: nil)
        guard case .image = outcome else { return nil }
        return await Task.detached(priority: .utility) { [weak self] () -> URL? in
            guard let self,
                  FileManager.default.fileExists(atPath: sourceURL.path) else {
                return nil
            }
            let ext = Self.imageExtension(forFileAt: sourceURL)
            let targetURL = Self.tempCoversDirectory.appendingPathComponent(
                Self.safeQuickLookFilename(coverArt: coverArt, full: true, ext: ext)
            )
            guard self.copyToTemp(from: sourceURL, to: targetURL) else { return nil }
            Self.pruneTempCoversIfNeeded(keeping: targetURL)
            return targetURL
        }.value
    }

    private func optimizedCoverFileURL(coverArt: String, displayPixels: Int) async -> URL? {
        let targetSize = max(displayPixels, 1000)
        _ = await resolveCover(coverArt: coverArt, size: targetSize)

        return await Task.detached(priority: .userInitiated) { [weak self] in
            self?.cachedQuickLookFileURL(coverArt: coverArt, displayPixels: displayPixels)
        }.value
    }

    private static func scheduleTempCoverPrune(keeping keepURL: URL) {
        Task.detached(priority: .utility) {
            Self.pruneTempCoversIfNeeded(keeping: keepURL)
        }
    }

    private static func pruneTempCoversIfNeeded(keeping keepURL: URL) {
        let fm = FileManager.default
        let dir = tempCoversDirectory
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ), files.count > maxTempCoverFiles else { return }

        let sorted = files.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        var remaining = sorted.count
        for file in sorted where remaining > maxTempCoverFiles {
            if file.standardizedFileURL == keepURL.standardizedFileURL { continue }
            try? fm.removeItem(at: file)
            remaining -= 1
        }
    }

    private func copyToTemp(from sourceURL: URL, to targetURL: URL) -> Bool {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: targetURL.path) {
            try? fileManager.removeItem(at: targetURL)
        }
        do {
            try fileManager.copyItem(at: sourceURL, to: targetURL)
            return true
        } catch {
            return false
        }
    }

    static func encodeJPEG(image: NSImage) -> Data? {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
    }
}
