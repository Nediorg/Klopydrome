import Foundation
import NavidromeClient
import AppKit
import CoreGraphics
import ImageIO
import os

extension CoverArtStore {
    func resolveCover(coverArt: String, size: Int?) async -> FetchOutcome {
        let snapshot = configurationSnapshot()
        let cache = snapshot.cache
        let client = snapshot.client
        let cacheKey = CacheManager.coverKey(coverArt: coverArt, size: size ?? 0)
        if let cache, let data = await cache.readData(for: .covers, key: cacheKey),
           let image = decodeImage(from: data, requestedSize: size) {
            coverLogger.debug("disk hit coverArt=\(coverArt, privacy: .private) size=\(size.map(String.init) ?? "orig", privacy: .private)")
            return .image(image)
        }
        if let size, size > 0, let larger = await findLargerCachedCoverOnDisk(coverArt: coverArt, than: size, cache: cache) {
            return .image(larger)
        }
        guard let client, client.isCircuitOpen?() != true else {
            if let fallback = await findAnyCachedCoverOnDisk(coverArt: coverArt, requestedSize: size, cache: cache) {
                return .image(fallback)
            }
            return .transient
        }
        guard let url = client.coverArtURL(id: coverArt, size: size) else {
            coverLogger.error("no url for coverArt=\(coverArt, privacy: .private) size=\(size.map(String.init) ?? "orig", privacy: .private)")
            return .dead
        }
        coverLogger.debug("fetch coverArt=\(coverArt, privacy: .private) url=\(url.absoluteString, privacy: .private)")
        let outcome = await fetch(url: url, cacheKey: cacheKey, requestedSize: size, client: client, cache: cache)
        if case .image = outcome, let cache, size == nil || (size ?? 0) >= 480 {
            let thumbKey = CacheManager.coverKey(coverArt: coverArt, size: 240)
            if thumbKey != cacheKey {
                await cache.removeFile(for: .covers, key: thumbKey)
            }
        }
        if case .transient = outcome,
           let fallback = await findAnyCachedCoverOnDisk(coverArt: coverArt, requestedSize: size, cache: cache) {
            return .image(fallback)
        }
        return outcome
    }

    func findAnyCachedCoverOnDisk(coverArt: String, requestedSize: Int?, cache: CacheManager? = nil) async -> NSImage? {
        guard let cache = cache ?? self.cache else { return nil }
        let fallbackSizes = CoverResolution.diskFallbackSizes
        let candidates: [Int]
        if let requested = requestedSize, requested > 0 {
            let larger = fallbackSizes.filter { $0 > requested }.sorted()
            let smaller = fallbackSizes.filter { $0 > 0 && $0 < requested }.sorted(by: >)
            candidates = larger + (fallbackSizes.contains(0) ? [0] : []) + smaller
        } else {
            candidates = fallbackSizes.filter { $0 > 0 }.sorted(by: >)
        }
        let keys = candidates.map { CacheManager.coverKey(coverArt: coverArt, size: $0) }
        guard let match = await cache.firstExistingData(for: .covers, keys: keys),
              let image = decodeImage(from: match.data, requestedSize: requestedSize) else {
            return nil
        }
        coverLogger.debug("disk reuse fallback coverArt=\(coverArt, privacy: .private) key=\(match.key, privacy: .private)")
        return image
    }

    private func findLargerCachedCoverOnDisk(coverArt: String, than size: Int, cache: CacheManager?) async -> NSImage? {
        guard let cache else { return nil }
        let keys = CoverResolution.candidateLargerSizes(than: size).map {
            CacheManager.coverKey(coverArt: coverArt, size: $0)
        }
        guard let match = await cache.firstExistingData(for: .covers, keys: keys),
              let image = decodeImage(from: match.data, requestedSize: size) else {
            return nil
        }
        coverLogger.debug("disk reuse larger coverArt=\(coverArt, privacy: .private) key=\(match.key, privacy: .private)")
        return image
    }

    func resolveArtist(artistURL: String, size: Int) async -> FetchOutcome {
        let snapshot = configurationSnapshot()
        let client = snapshot.client
        let cache = snapshot.cache
        let resolved: URL?
        if let url = URL(string: artistURL), url.scheme != nil {
            resolved = url
        } else if let base = client?.config.baseURL {
            resolved = URL(string: artistURL, relativeTo: base)?.absoluteURL
        } else {
            resolved = nil
        }
        guard let resolved else { return client == nil ? .transient : .dead }
        let cacheKey = CacheManager.metadataKey(endpoint: "artistImage",
                                                params: [URLQueryItem(name: "url", value: resolved.absoluteString)])
        if let cache, let data = await cache.readData(for: .covers, key: cacheKey),
           let image = decodeImage(from: data, requestedSize: size) {
            return .image(image)
        }
        guard let client, client.isCircuitOpen?() != true else { return .transient }
        return await fetch(url: resolved, cacheKey: cacheKey, requestedSize: size, client: client, cache: cache)
    }

    func fetch(
        url: URL,
        cacheKey: String?,
        requestedSize: Int?,
        client: SubsonicClient? = nil,
        cache: CacheManager? = nil
    ) async -> FetchOutcome {
        guard !Task.isCancelled else { return .transient }
        let snapshot = configurationSnapshot()
        let activeClient = client ?? snapshot.client
        let activeCache = cache ?? snapshot.cache
        if activeClient?.isCircuitOpen?() == true { return .transient }
        coverLogger.debug("gate acquire url=\(url.absoluteString, privacy: .private)")
        let outcome = await gate.execute { [weak self] () -> FetchOutcome in
            guard let self, !Task.isCancelled else { return .transient }
            return await self.performAuthorizedCoverFetch(
                url: url,
                cacheKey: cacheKey,
                requestedSize: requestedSize,
                activeClient: activeClient,
                activeCache: activeCache
            )
        }
        return outcome ?? .transient
    }

    private func performAuthorizedCoverFetch(
        url: URL,
        cacheKey: String?,
        requestedSize: Int?,
        activeClient: SubsonicClient?,
        activeCache: CacheManager?
    ) async -> FetchOutcome {
        if activeClient?.isCircuitOpen?() == true { return .transient }
        coverLogger.debug("gate acquired url=\(url.absoluteString, privacy: .private)")
        do {
            var request = URLRequest(url: url)
            if let cookieHeader = activeClient?.cookieHeader(for: url), !cookieHeader.isEmpty {
                request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }
            let (data, response) = try await self.session.data(for: request)
            let http = response as? HTTPURLResponse
            if let http { activeClient?.cookieJar?.captureCookies(from: http) }
            return await self.processCoverFetchResponse(
                data: data,
                http: http,
                requestContext: (url: url, cacheKey: cacheKey, requestedSize: requestedSize),
                activeClient: activeClient,
                activeCache: activeCache
            )
        } catch {
            coverLogger.error("fetch error url=\(url.absoluteString, privacy: .private) \(error.localizedDescription, privacy: .private)")
            self.reportCoverTransportFailure(error, client: activeClient)
            return Self.classifyFetchError(error)
        }
    }

    private func processCoverFetchResponse(
        data: Data,
        http: HTTPURLResponse?,
        requestContext: (url: URL, cacheKey: String?, requestedSize: Int?),
        activeClient: SubsonicClient?,
        activeCache: CacheManager?
    ) async -> FetchOutcome {
        let url = requestContext.url
        let cacheKey = requestContext.cacheKey
        let requestedSize = requestContext.requestedSize
        let expectedHost = activeClient?.config.baseURL.host?.lowercased()
        let isSSOServer = url.host?.lowercased() == expectedHost && activeClient?.config.authMode == .sso
        if isSSOServer, let responseHost = http?.url?.host?.lowercased(), responseHost != expectedHost {
            activeClient?.onHealthEvent?(.failure(.authFailure, message: SubsonicError.authRequired.localizedDescription))
            return .transient
        }
        guard http?.statusCode == 200 else {
            let code = http?.statusCode ?? -1
            coverLogger.debug("fetch http \(code) url=\(url.absoluteString, privacy: .private)")
            if isSSOServer, code == 401 || code == 403 {
                activeClient?.onHealthEvent?(.failure(.authFailure, message: SubsonicError.authRequired.localizedDescription))
                return .transient
            }
            self.reportCoverHTTPFailure(statusCode: code, client: activeClient)
            return code == 404 ? .dead : .transient
        }
        guard let image = self.decodeImage(from: data, requestedSize: requestedSize) else {
            if TransportErrorClassifier.isProxyErrorHTML(data, contentType: http?.value(forHTTPHeaderField: "Content-Type")) {
                if isSSOServer {
                    activeClient?.onHealthEvent?(.failure(.authFailure, message: SubsonicError.authRequired.localizedDescription))
                } else {
                    activeClient?.onHealthEvent?(.failure(.serverError(502), message: nil))
                }
                return .transient
            }
            coverLogger.debug("fetch bad data url=\(url.absoluteString, privacy: .private) bytes=\(data.count)")
            return .dead
        }
        if let cacheKey, let activeCache {
            _ = try? await activeCache.write(data: data, to: .covers, key: cacheKey)
        }
        coverLogger.debug("fetch ok url=\(url.absoluteString, privacy: .private) bytes=\(data.count)")
        return .image(image)
    }

    private func reportCoverHTTPFailure(statusCode: Int, client: SubsonicClient?) {
        let kind = TransportErrorClassifier.classifyHTTPStatus(statusCode)
        switch kind {
        case .serverError, .authFailure:
            client?.onHealthEvent?(.failure(kind, message: nil))
        case .noNetwork, .serverUnreachable, .clientError, .cancelled:
            break
        }
    }

    private func reportCoverTransportFailure(_ error: Error, client: SubsonicClient?) {
        let kind = TransportErrorClassifier.classify(error)
        switch kind {
        case .noNetwork, .serverUnreachable, .serverError, .authFailure:
            client?.onHealthEvent?(.failure(kind, message: error.localizedDescription))
        case .clientError, .cancelled:
            break
        }
    }

    static func classifyFetchError(_ error: Error) -> FetchOutcome {
        if error is CancellationError || Task.isCancelled { return .transient }
        switch TransportErrorClassifier.classify(error) {
        case .cancelled, .noNetwork, .serverUnreachable, .serverError:
            return .transient
        case .authFailure, .clientError:
            return .dead
        }
    }

    func decodeImage(from data: Data, requestedSize: Int?) -> NSImage? {
        let targetSide = requestedSize.map(CGFloat.init) ?? Self.maxDecodedSide
        let maxPixelSize = Int(targetSide)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return NSImage(data: data).map { bounded($0, requestedSize: requestedSize) }
        }
        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        }
        guard let fallback = NSImage(data: data) else { return nil }
        return bounded(fallback, requestedSize: requestedSize)
    }

    func bounded(_ image: NSImage, requestedSize: Int?) -> NSImage {
        let targetSide = requestedSize.map(CGFloat.init) ?? Self.maxDecodedSide
        let pixelWidth: CGFloat
        let pixelHeight: CGFloat
        if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
            pixelWidth = CGFloat(rep.pixelsWide)
            pixelHeight = CGFloat(rep.pixelsHigh)
        } else {
            pixelWidth = image.size.width
            pixelHeight = image.size.height
        }
        let largest = max(pixelWidth, pixelHeight)
        guard largest > targetSide else { return image }
        let scale = targetSide / largest
        let targetSize = NSSize(width: pixelWidth * scale, height: pixelHeight * scale)
        guard let ctx = CGContext(data: nil,
                                  width: max(1, Int(targetSize.width.rounded())),
                                  height: max(1, Int(targetSize.height.rounded())),
                                  bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        ctx.interpolationQuality = .high

        var proposedRect = CGRect(origin: .zero, size: image.size)
        if let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
            ?? (image.representations.compactMap { ($0 as? NSBitmapImageRep)?.cgImage }.first) {
            ctx.draw(cgImage, in: CGRect(origin: .zero, size: targetSize))
        } else {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            image.draw(in: CGRect(origin: .zero, size: targetSize))
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let scaled = ctx.makeImage() else { return image }
        return NSImage(cgImage: scaled, size: targetSize)
    }
}
