import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

final class TrackDropDestinationView: NSView {
    static let pasteboardType = NSPasteboard.PasteboardType(UTType.trackDragPayload.identifier)

    var isDropEnabled = true {
        didSet {
            guard isDropEnabled != oldValue else { return }
            syncRegisteredTypes()
            if !isDropEnabled {
                clearTargetedAsyncIfNeeded()
            }
        }
    }
    var onTargetedChange: ((Bool) -> Void)?
    var onTargetedLocation: ((NSPoint?, CGFloat) -> Void)?
    var onDrop: ((TrackDragPayload) -> Bool)?
    var onDropAtLocation: ((TrackDragPayload, NSPoint, CGFloat) -> Bool)?

    private var isCurrentlyTargeted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        clipsToBounds = true
        syncRegisteredTypes()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipsToBounds = true
        syncRegisteredTypes()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            clearTargetedAsyncIfNeeded()
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAccept(sender) else {
            updateTargeted(false)
            onTargetedLocation?(nil, bounds.height)
            return []
        }
        updateTargeted(true)
        onTargetedLocation?(convert(sender.draggingLocation, from: nil), bounds.height)
        return preferredOperation(for: sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard canAccept(sender) else {
            updateTargeted(false)
            onTargetedLocation?(nil, bounds.height)
            return []
        }
        updateTargeted(true)
        onTargetedLocation?(convert(sender.draggingLocation, from: nil), bounds.height)
        return preferredOperation(for: sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        updateTargeted(false)
        onTargetedLocation?(nil, bounds.height)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        updateTargeted(false)
        onTargetedLocation?(nil, bounds.height)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        canAccept(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        updateTargeted(false)
        onTargetedLocation?(nil, bounds.height)
        guard isDropEnabled,
              let payload = Self.decodePayload(from: sender.draggingPasteboard) else {
            return false
        }
        if let onDropAtLocation {
            return onDropAtLocation(payload, convert(sender.draggingLocation, from: nil), bounds.height)
        }
        return onDrop?(payload) ?? false
    }

    static func decodePayload(from pasteboard: NSPasteboard) -> TrackDragPayload? {
        if let data = pasteboard.data(forType: pasteboardType),
           let payload = try? JSONDecoder().decode(TrackDragPayload.self, from: data) {
            return payload
        }
        for item in pasteboard.pasteboardItems ?? [] {
            if let data = item.data(forType: pasteboardType),
               let payload = try? JSONDecoder().decode(TrackDragPayload.self, from: data) {
                return payload
            }
        }
        return nil
    }

    private func syncRegisteredTypes() {
        if isDropEnabled {
            registerForDraggedTypes([Self.pasteboardType])
        } else {
            unregisterDraggedTypes()
        }
    }

    private func canAccept(_ sender: NSDraggingInfo) -> Bool {
        isDropEnabled && sender.draggingPasteboard.availableType(from: [Self.pasteboardType]) != nil
    }

    private func preferredOperation(for sender: NSDraggingInfo) -> NSDragOperation {
        let mask = sender.draggingSourceOperationMask
        if mask.contains(.move) {
            return .move
        }
        if mask.contains(.copy) {
            return .copy
        }
        return .generic
    }

    private func updateTargeted(_ targeted: Bool) {
        guard isCurrentlyTargeted != targeted else { return }
        isCurrentlyTargeted = targeted
        onTargetedChange?(targeted)
    }

    private func clearTargetedAsyncIfNeeded() {
        guard isCurrentlyTargeted else { return }
        isCurrentlyTargeted = false
        let callback = onTargetedChange
        let locationCallback = onTargetedLocation
        let height = bounds.height
        DispatchQueue.main.async {
            callback?(false)
            locationCallback?(nil, height)
        }
    }
}

private struct TrackDropDestinationRepresentable: NSViewRepresentable {
    let isEnabled: Bool
    let onTargetedChange: ((Bool) -> Void)?
    var onTargetedLocation: ((NSPoint?, CGFloat) -> Void)? = nil
    let onDrop: (TrackDragPayload) -> Bool
    var onDropAtLocation: ((TrackDragPayload, NSPoint, CGFloat) -> Bool)? = nil

    func makeNSView(context: Context) -> TrackDropDestinationView {
        let view = TrackDropDestinationView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: TrackDropDestinationView, context: Context) {
        nsView.isDropEnabled = isEnabled
        nsView.onTargetedChange = onTargetedChange
        nsView.onTargetedLocation = onTargetedLocation
        nsView.onDrop = onDrop
        nsView.onDropAtLocation = onDropAtLocation
    }
}

extension View {
    func trackDropDestination(
        isEnabled: Bool = true,
        isTargeted: ((Bool) -> Void)? = nil,
        onDrop: @escaping (TrackDragPayload) -> Bool
    ) -> some View {
        background(
            TrackDropDestinationRepresentable(
                isEnabled: isEnabled,
                onTargetedChange: isTargeted,
                onDrop: onDrop
            )
        )
    }

    func trackListDropDestination(
        isEnabled: Bool = true,
        onTargetedLocation: @escaping (NSPoint?, CGFloat) -> Void,
        onDrop: @escaping (TrackDragPayload, NSPoint, CGFloat) -> Bool
    ) -> some View {
        background(
            TrackDropDestinationRepresentable(
                isEnabled: isEnabled,
                onTargetedChange: nil,
                onTargetedLocation: onTargetedLocation,
                onDrop: { _ in false },
                onDropAtLocation: onDrop
            )
        )
    }
}

struct PlaylistRowReorderModifier: ViewModifier {
    let isEnabled: Bool
    let onDrop: (TrackDragPayload) -> Void

    @State private var isTargeted = false

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .trackDropDestination(
                    isEnabled: true,
                    isTargeted: { targeted in
                        isTargeted = targeted
                    },
                    onDrop: { payload in
                        onDrop(payload)
                        return true
                    }
                )
                .overlay(alignment: .top) {
                    if isTargeted {
                        Rectangle()
                            .fill(AMColor.accent)
                            .frame(height: 2)
                            .padding(.horizontal, 4)
                    }
                }
        } else {
            content
        }
    }
}

struct PlaylistContainerDropModifier: ViewModifier {
    let isEnabled: Bool
    let rowCount: Int
    let rowHeight: CGFloat
    let onDropAtRowIndex: (Int, TrackDragPayload) -> Void

    @State private var targetedRowIndex: Int?

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .trackListDropDestination(
                    isEnabled: true,
                    onTargetedLocation: { localPoint, boundsHeight in
                        guard let localPoint else {
                            if targetedRowIndex != nil { targetedRowIndex = nil }
                            return
                        }
                        let next = resolvedRowIndex(localPoint: localPoint, boundsHeight: boundsHeight)
                        if targetedRowIndex != next {
                            targetedRowIndex = next
                        }
                    },
                    onDrop: { payload, localPoint, boundsHeight in
                        targetedRowIndex = nil
                        let idx = resolvedRowIndex(localPoint: localPoint, boundsHeight: boundsHeight)
                        onDropAtRowIndex(idx, payload)
                        return true
                    }
                )
                .overlay(alignment: .top) {
                    if let targetedRowIndex {
                        Rectangle()
                            .fill(AMColor.accent)
                            .frame(height: 2)
                            .padding(.horizontal, 4)
                            .offset(y: max(0, CGFloat(targetedRowIndex) * rowHeight - 1))
                            .allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }

    static func resolvedRowIndex(localPoint: NSPoint, boundsHeight: CGFloat, rowHeight: CGFloat, rowCount: Int) -> Int {
        let topY = boundsHeight - localPoint.y
        let raw = Int(floor((topY + rowHeight * 0.5) / rowHeight))
        return min(max(0, raw), rowCount)
    }

    private func resolvedRowIndex(localPoint: NSPoint, boundsHeight: CGFloat) -> Int {
        Self.resolvedRowIndex(localPoint: localPoint, boundsHeight: boundsHeight, rowHeight: rowHeight, rowCount: rowCount)
    }
}
