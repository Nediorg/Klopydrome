import AppKit
import CoreTransferable
import Foundation
import NavidromeClient
import UniformTypeIdentifiers
import XCTest
@testable import Klopydrome

final class TrackFileExportTests: XCTestCase {
    func testExportFilenameFormattingAndSanitization() {
        let songWithArtist = SubsonicSong(
            id: "s-1",
            title: "Track: One/Two",
            artist: "Artist\\Alpha",
            suffix: "flac"
        )
        XCTAssertEqual(
            TrackDownload.exportFilename(for: songWithArtist),
            "Artist-Alpha - Track- One-Two.flac"
        )

        let songWithoutArtist = SubsonicSong(
            id: "s-2",
            title: "Solo Track",
            artist: nil,
            suffix: nil
        )
        XCTAssertEqual(
            TrackDownload.exportFilename(for: songWithoutArtist),
            "Solo Track.mp3"
        )

        XCTAssertEqual(
            TrackDownload.exportFilename(for: songWithArtist, fileExtension: "m4a"),
            "Artist-Alpha - Track- One-Two.m4a"
        )
    }

    func testPayloadExportInfoRoundTripAndGating() throws {
        let info = TrackDragPayload.ExportInfo(suggestedFilename: "Artist Alpha - Track 1.flac", canExport: true)
        let single = TrackDragPayload.song("s-1", exportInfo: info)
        let data = try JSONEncoder().encode(single)
        let decoded = try JSONDecoder().decode(TrackDragPayload.self, from: data)
        XCTAssertEqual(single, decoded)
        XCTAssertTrue(single.canExportSingleFile)

        let rawJSON = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(rawJSON.contains("http"))
        XCTAssertFalse(rawJSON.contains("token"))

        let multi = TrackDragPayload.songs(["s-1", "s-2"], exportInfo: info)
        XCTAssertFalse(multi.canExportSingleFile)
        XCTAssertNil(multi.exportInfo)

        let album = TrackDragPayload.album("alb-1")
        XCTAssertFalse(album.canExportSingleFile)

        let disabled = TrackDragPayload.song(
            "s-1",
            exportInfo: TrackDragPayload.ExportInfo(suggestedFilename: "Track 1.mp3", canExport: false)
        )
        XCTAssertFalse(disabled.canExportSingleFile)

        let queueItem = TrackDragPayload.queueItem(index: 0, songID: "s-1", exportInfo: info)
        XCTAssertTrue(queueItem.canExportSingleFile)

        let playlistTrack = TrackDragPayload.playlistTrack(
            playlistID: "pl-1",
            index: 0,
            songID: "s-1",
            exportInfo: info
        )
        XCTAssertTrue(playlistTrack.canExportSingleFile)
    }

    func testDownloadTrackThrowsWhenOfflineAndUncached() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrackFileExportOffline-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let exporter = TrackFileExporter(rootDirectory: tempRoot, ttl: 600)
        exporter.configure(environment: TrackFileExporter.Environment(
            cache: nil,
            client: nil,
            allowsNetworkRequests: false,
            configuredFormat: nil,
            maxBitRate: 0
        ))

        let payload = TrackDragPayload.song(
            "s-missing",
            exportInfo: TrackDragPayload.ExportInfo(
                suggestedFilename: "Artist Beta - Track Two.mp3",
                canExport: true,
                suffix: "mp3",
                duration: 180
            )
        )
        let destination = tempRoot.appendingPathComponent("out.mp3")
        do {
            try await exporter.downloadTrack(for: payload, to: destination)
            XCTFail("Expected TrackFileExportError.unavailable")
        } catch let error as TrackFileExportError {
            XCTAssertEqual(error, .unavailable)
        }
    }

    func testPruneExpiredDirectoriesRemovesOnlyStaleEntries() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrackFileExportPrune-\(UUID().uuidString)", isDirectory: true)
        let staleDir = tempRoot.appendingPathComponent("stale", isDirectory: true)
        let freshDir = tempRoot.appendingPathComponent("fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: staleDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: freshDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let oldDate = Date().addingTimeInterval(-3600)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: staleDir.path)

        TrackFileExporter.pruneExpiredDirectories(in: tempRoot, olderThan: 600)

        XCTAssertFalse(FileManager.default.fileExists(atPath: staleDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: freshDir.path))
    }

    func testLocalCachedURLResolvesExistingFileAndReturnsNilForUncached() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrackFileLocalCached-\(UUID().uuidString)", isDirectory: true)
        let cacheRoot = tempRoot.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let cache = CacheManager(rootURL: cacheRoot)
        let audioBytes = makeValidFLACData(size: 8192)
        _ = try await cache.write(
            data: audioBytes,
            to: .streams,
            key: CacheManager.streamKey(songId: "s-local", suffix: "flac")
        )

        let exporter = TrackFileExporter(rootDirectory: tempRoot, ttl: 600)
        exporter.configure(environment: .init(
            cache: cache, client: nil, allowsNetworkRequests: false, configuredFormat: nil, maxBitRate: 0
        ))

        let info = TrackDragPayload.ExportInfo(
            suggestedFilename: "Artist Alpha - Track 1.flac",
            canExport: true,
            suffix: "flac",
            duration: 1
        )
        let found = exporter.localCachedURL(for: "s-local", info: info)
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.pathExtension, "flac")

        let missing = exporter.localCachedURL(for: "s-other", info: info)
        XCTAssertNil(missing)
    }

    func testTrackFilePromiseProviderExposesInternalPayloadFirst() throws {
        let payload = TrackDragPayload.playlistTrack(
            playlistID: "pl-1",
            index: 3,
            songID: "s-1",
            exportInfo: .init(suggestedFilename: "Artist Alpha - Track 1.flac", canExport: true, suffix: "flac")
        )
        let provider = TrackFilePromiseProvider(
            payload: payload,
            suggestedFilename: "Artist Alpha - Track 1.flac"
        )
        let pasteboard = NSPasteboard.withUniqueName()
        let types = provider.writableTypes(for: pasteboard)
        let internalType = NSPasteboard.PasteboardType(UTType.trackDragPayload.identifier)
        XCTAssertEqual(types.first, internalType)

        let raw = try XCTUnwrap(provider.pasteboardPropertyList(forType: internalType) as? Data)
        let decoded = try JSONDecoder().decode(TrackDragPayload.self, from: raw)
        XCTAssertEqual(decoded, payload)
    }

    @MainActor
    func testWindowResizeZoneBlocksEdgesAndCornersOnResizableWindow() {
        let size = NSSize(width: 280, height: 600)

        XCTAssertTrue(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 4, y: 300), windowSize: size, isResizable: true))
        XCTAssertTrue(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 276, y: 300), windowSize: size, isResizable: true))
        XCTAssertTrue(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 140, y: 6), windowSize: size, isResizable: true))
        XCTAssertTrue(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 140, y: 595), windowSize: size, isResizable: true))
        XCTAssertTrue(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 14, y: 14), windowSize: size, isResizable: true))
        XCTAssertTrue(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 266, y: 586), windowSize: size, isResizable: true))
        XCTAssertTrue(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: -2, y: 200), windowSize: size, isResizable: true))

        XCTAssertFalse(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 14, y: 100), windowSize: size, isResizable: true))
        XCTAssertFalse(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 140, y: 300), windowSize: size, isResizable: true))
        XCTAssertFalse(TrackDragCoordinator.isInWindowResizeZone(NSPoint(x: 2, y: 2), windowSize: size, isResizable: false))
    }

    @MainActor
    func testTrackDropDestinationAcceptsFilePromiseAndPasteboardItemPayloads() throws {
        let info = TrackDragPayload.ExportInfo(
            suggestedFilename: "Artist Alpha - Track 1.flac",
            canExport: true,
            suffix: "flac"
        )
        let promisePayload = TrackDragPayload.queueItem(index: 1, songID: "s-promise", exportInfo: info)
        let promiseProvider = TrackFilePromiseProvider(
            payload: promisePayload,
            suggestedFilename: info.suggestedFilename
        )

        let dropView = TrackDropDestinationView(frame: NSRect(x: 0, y: 0, width: 240, height: 48))
        XCTAssertNil(dropView.hitTest(NSPoint(x: 20, y: 20)))

        var targetedTransitions: [Bool] = []
        var droppedPayloads: [TrackDragPayload] = []
        dropView.onTargetedChange = { targetedTransitions.append($0) }
        dropView.onDrop = { payload in
            droppedPayloads.append(payload)
            return true
        }

        let promisePasteboard = NSPasteboard.withUniqueName()
        defer { promisePasteboard.releaseGlobally() }
        promisePasteboard.clearContents()
        promisePasteboard.writeObjects([promiseProvider])
        let promiseDrag = MockDraggingInfo(pasteboard: promisePasteboard, operationMask: [.move, .copy])

        XCTAssertEqual(dropView.draggingEntered(promiseDrag), .move)
        XCTAssertTrue(dropView.prepareForDragOperation(promiseDrag))
        XCTAssertTrue(dropView.performDragOperation(promiseDrag))
        XCTAssertEqual(droppedPayloads, [promisePayload])
        XCTAssertEqual(targetedTransitions, [true, false])

        let itemPayload = TrackDragPayload.queueItem(index: 2, songID: "s-cached", exportInfo: info)
        let item = NSPasteboardItem()
        item.setData(try JSONEncoder().encode(itemPayload), forType: TrackDropDestinationView.pasteboardType)
        let itemPasteboard = NSPasteboard.withUniqueName()
        defer { itemPasteboard.releaseGlobally() }
        itemPasteboard.clearContents()
        itemPasteboard.writeObjects([item])
        let itemDrag = MockDraggingInfo(pasteboard: itemPasteboard, operationMask: .copy)

        XCTAssertEqual(dropView.draggingEntered(itemDrag), .copy)
        XCTAssertTrue(dropView.performDragOperation(itemDrag))
        XCTAssertEqual(droppedPayloads, [promisePayload, itemPayload])

        dropView.isDropEnabled = false
        XCTAssertEqual(dropView.draggingEntered(itemDrag), [])
        XCTAssertFalse(dropView.performDragOperation(itemDrag))
    }

    private func makeValidFLACData(size: Int) -> Data {
        var bytes = [UInt8](repeating: 0xAA, count: max(size, 4096))
        bytes[0] = 0x66
        bytes[1] = 0x4C
        bytes[2] = 0x61
        bytes[3] = 0x43
        return Data(bytes)
    }
}

private final class MockDraggingInfo: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    let operationMask: NSDragOperation

    init(pasteboard: NSPasteboard, operationMask: NSDragOperation) {
        self.pasteboard = pasteboard
        self.operationMask = operationMask
    }

    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { operationMask }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to screenPoint: NSPoint) {}

    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions,
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}

    func resetSpringLoading() {}
}
