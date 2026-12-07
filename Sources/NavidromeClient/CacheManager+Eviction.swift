import Foundation

extension CacheManager {
    nonisolated static func sanitizeKey(_ key: String) -> String {
        let (cleaned, wasLossy) = stripUnsafeScalars(from: key)
        guard !cleaned.isEmpty else { return "unnamed-\(sha256(key).prefix(8))" }
        if !wasLossy && cleaned.utf8.count <= maxFilenameUTF8Bytes {
            return cleaned
        }
        return hashedKeyName(cleaned: cleaned, original: key)
    }

    private nonisolated static func stripUnsafeScalars(from key: String) -> (String, Bool) {
        var result = String.UnicodeScalarView()
        result.reserveCapacity(key.unicodeScalars.count)
        var previousWasDot = false
        var wasLossy = false
        for scalar in key.unicodeScalars {
            let safeScalar: Unicode.Scalar
            if allowedSanitizeScalars.contains(scalar) {
                safeScalar = scalar
            } else {
                safeScalar = "_"
                wasLossy = true
            }
            if safeScalar == "." {
                if previousWasDot || result.isEmpty {
                    wasLossy = true
                    continue
                }
                previousWasDot = true
            } else {
                previousWasDot = false
            }
            result.append(safeScalar)
        }
        while result.last == "." {
            result.removeLast()
            wasLossy = true
        }
        return (String(result), wasLossy)
    }

    private nonisolated static func hashedKeyName(cleaned: String, original: String) -> String {
        let suffixHash = sha256(original).prefix(8)
        if let dotIndex = cleaned.lastIndex(of: "."), dotIndex != cleaned.startIndex {
            let extPart = String(cleaned[dotIndex...])
            let stemPart = String(cleaned[..<dotIndex])
            if extPart.utf8.count <= 16 {
                let maxStemBytes = max(1, maxFilenameUTF8Bytes - extPart.utf8.count - 9)
                return "\(truncateUTF8(stemPart, maxBytes: maxStemBytes))-\(suffixHash)\(extPart)"
            }
        }
        let maxStemBytes = max(1, maxFilenameUTF8Bytes - 9)
        return "\(truncateUTF8(cleaned, maxBytes: maxStemBytes))-\(suffixHash)"
    }

    private nonisolated static func truncateUTF8(_ string: String, maxBytes: Int) -> String {
        guard string.utf8.count > maxBytes else { return string }
        var out = String.UnicodeScalarView()
        var byteCount = 0
        for scalar in string.unicodeScalars {
            let scalarBytes = scalar.utf8.count
            if byteCount + scalarBytes > maxBytes { break }
            out.append(scalar)
            byteCount += scalarBytes
        }
        return String(out)
    }

    func ensureTotals() async {
        while !totalsLoaded {
            if let existing = totalsTask {
                await existing.value
                continue
            }
            let generation = totalsGeneration
            let directories = CacheKind.allCases.map { ($0, directory(for: $0)) }
            let task = Task<Void, Never> {
                let scanned = await Task.detached(priority: .utility) {
                    await withTaskGroup(of: (CacheKind, Int).self) { group in
                        for (kind, dir) in directories {
                            group.addTask { (kind, Self.scanStoreBytes(in: dir)) }
                        }
                        var result: [CacheKind: Int] = [:]
                        for await (kind, count) in group {
                            result[kind] = count
                        }
                        return result
                    }
                }.value
                self.finishTotalsScan(scanned, generation: generation)
            }
            totalsTask = task
            await task.value
        }
    }

    private func finishTotalsScan(_ scanned: [CacheKind: Int], generation: Int) {
        totalsTask = nil
        if !totalsLoaded && totalsGeneration == generation {
            kindTotals = scanned
            totalsLoaded = true
            recomputeProtectedStreamsBytes()
        }
    }

    func evictIfNeeded(excluding: (CacheKind, String)? = nil) async {
        await ensureTotals()
        for kind in CacheKind.allCases {
            if kind == .streams && streamsProtectedOnly { continue }
            let limit = kindLimit(kind)
            let evictable = kind == .streams
                ? max(0, (kindTotals[kind] ?? 0) - protectedStreamsBytes)
                : (kindTotals[kind] ?? 0)
            if evictable > limit {
                await evict(kind, toTarget: lowWaterTarget(for: limit), excluding: excluding)
            }
        }
        let evictableTotal = max(0, totalBytes() - protectedStreamsBytes)
        if !totalProtectedOnly && evictableTotal > limits.maxTotalBytes {
            await evict(totalTarget: lowWaterTarget(for: limits.maxTotalBytes), excluding: excluding)
        }
    }

    private func lowWaterTarget(for limit: Int) -> Int {
        guard limit > 0 else { return 0 }
        return max(0, Int(Double(limit) * 0.85))
    }

    private func kindLimit(_ kind: CacheKind) -> Int {
        switch kind {
        case .covers: return limits.maxCoversBytes
        case .streams: return limits.maxStreamsBytes
        case .metadata: return limits.maxMetadataBytes
        }
    }

    private struct CacheFileEntry {
        let kind: CacheKind
        let url: URL
        let date: Date
        let size: Int
    }

    private func files(in kind: CacheKind) -> [CacheFileEntry] {
        let dir = directory(for: kind)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
        ) else { return [] }
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [
                .contentModificationDateKey, .isRegularFileKey, .fileSizeKey
            ]), values.isRegularFile == true, let date = values.contentModificationDate else {
                return nil
            }
            return CacheFileEntry(kind: kind, url: url, date: date, size: values.fileSize ?? 0)
        }.sorted { $0.date < $1.date }
    }

    private struct EvictionResult {
        let remainingTotal: Int
        let remainingEvictable: Int
        let protectedTotal: Int
        let removedByKind: [CacheKind: Int]
        let evictedStreams: [String]
    }

    private func evictEntries(
        _ entries: [CacheFileEntry],
        toTarget target: Int,
        excluding: (CacheKind, String)?
    ) -> EvictionResult {
        var total = 0
        var protectedTotal = 0
        for entry in entries {
            total += entry.size
            if entry.kind == .streams && protectedKeys.contains(entry.url.lastPathComponent) {
                protectedTotal += entry.size
            }
        }
        var evictable = max(0, total - protectedTotal)
        guard evictable > target else {
            return EvictionResult(
                remainingTotal: total,
                remainingEvictable: evictable,
                protectedTotal: protectedTotal,
                removedByKind: [:],
                evictedStreams: []
            )
        }
        var removedByKind: [CacheKind: Int] = [:]
        var evictedStreams: [String] = []
        for entry in entries {
            if evictable <= target { break }
            let name = entry.url.lastPathComponent
            if entry.kind == .streams && protectedKeys.contains(name) {
                continue
            }
            if let excluding, excluding.0 == entry.kind && excluding.1 == name {
                continue
            }
            if (try? fileManager.removeItem(at: entry.url)) != nil {
                total -= entry.size
                evictable -= entry.size
                removedByKind[entry.kind, default: 0] += entry.size
                if entry.kind == .streams {
                    evictedStreams.append(name)
                }
            }
        }
        return EvictionResult(
            remainingTotal: total,
            remainingEvictable: evictable,
            protectedTotal: protectedTotal,
            removedByKind: removedByKind,
            evictedStreams: evictedStreams
        )
    }

    private func evict(_ kind: CacheKind, toTarget target: Int, excluding: (CacheKind, String)?) async {
        let result = evictEntries(files(in: kind), toTarget: target, excluding: excluding)
        kindTotals[kind] = max(0, result.remainingTotal)
        if kind == .streams {
            protectedStreamsBytes = result.protectedTotal
            if result.remainingEvictable > target {
                streamsProtectedOnly = true
            }
        }
        if !result.evictedStreams.isEmpty {
            onStreamsEvicted?(result.evictedStreams)
        }
    }

    private func evict(totalTarget target: Int, excluding: (CacheKind, String)?) async {
        let all = CacheKind.allCases.flatMap { files(in: $0) }.sorted { $0.date < $1.date }
        var scannedByKind: [CacheKind: Int] = [:]
        for entry in all {
            scannedByKind[entry.kind, default: 0] += entry.size
        }
        let result = evictEntries(all, toTarget: target, excluding: excluding)
        for kind in CacheKind.allCases {
            let scanned = scannedByKind[kind] ?? 0
            let removed = result.removedByKind[kind] ?? 0
            kindTotals[kind] = max(0, scanned - removed)
        }
        protectedStreamsBytes = result.protectedTotal
        if result.remainingEvictable > target {
            totalProtectedOnly = true
        }
        if !result.evictedStreams.isEmpty {
            onStreamsEvicted?(result.evictedStreams)
        }
    }

    func fileSize(_ url: URL) -> Int {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.intValue
    }
}
