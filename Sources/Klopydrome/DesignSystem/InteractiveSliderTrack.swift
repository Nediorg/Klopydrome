import AppKit
import NavidromeClient
import SwiftUI

struct InteractiveSliderTrack: NSViewRepresentable {
    var onDragStarted: (() -> Void)?
    var onDragChanged: ((CGFloat) -> Void)?
    var onDragEnded: ((CGFloat) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onScrollWheel: ((Float) -> Void)?
    var calculateProgress: ((CGPoint, CGSize) -> CGFloat)?

    func makeNSView(context: Context) -> InteractiveSliderTrackView {
        let view = InteractiveSliderTrackView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: InteractiveSliderTrackView, context: Context) {
        nsView.onDragStarted = onDragStarted
        nsView.onDragChanged = onDragChanged
        nsView.onDragEnded = onDragEnded
        nsView.onHoverChanged = onHoverChanged
        nsView.onScrollWheel = onScrollWheel
        nsView.calculateProgress = calculateProgress
    }
}

final class InteractiveSliderTrackView: NSControl {
    var onDragStarted: (() -> Void)?
    var onDragChanged: ((CGFloat) -> Void)?
    var onDragEnded: ((CGFloat) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onScrollWheel: ((Float) -> Void)?
    var calculateProgress: ((CGPoint, CGSize) -> CGFloat)?

    private(set) var lastReportedProgress: CGFloat = 0
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        self.trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func scrollWheel(with event: NSEvent) {
        if let onScrollWheel {
            let delta = Float(event.scrollingDeltaY + event.scrollingDeltaX * 0.5)
            let multiplier: Float = event.hasPreciseScrollingDeltas ? 0.005 : 0.02
            onScrollWheel(delta * multiplier)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        onDragStarted?()
        handleProgress(from: event)

        guard let window else {
            onDragEnded?(lastReportedProgress)
            return
        }

        var keepTracking = true
        while keepTracking {
            guard let nextEvent = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else {
                onDragEnded?(lastReportedProgress)
                break
            }
            switch nextEvent.type {
            case .leftMouseDragged:
                handleProgress(from: nextEvent)
            case .leftMouseUp:
                handleProgress(from: nextEvent)
                onDragEnded?(lastReportedProgress)
                keepTracking = false
            default:
                break
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        handleProgress(from: event)
    }

    override func mouseUp(with event: NSEvent) {
        handleProgress(from: event)
        onDragEnded?(lastReportedProgress)
    }

    private func handleProgress(from event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        let progress = computeProgress(at: localPoint, size: bounds.size)
        lastReportedProgress = progress
        onDragChanged?(progress)
    }

    private func computeProgress(at point: CGPoint, size: CGSize) -> CGFloat {
        if let custom = calculateProgress {
            return custom(point, size)
        }
        guard size.width > 0 else { return 0 }
        return min(max(point.x / size.width, 0), 1)
    }
}

extension View {
    func volumeSliderAccessibility(value: Binding<Float>) -> some View {
        focusable()
            .onKeyPress(.leftArrow) {
                value.wrappedValue = max(0, value.wrappedValue - 0.05)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                value.wrappedValue = min(1, value.wrappedValue + 0.05)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Volume".localized)
            .accessibilityValue(Double(value.wrappedValue).formatted(.percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                let delta: Float = direction == .increment ? 0.05 : -0.05
                value.wrappedValue = min(max(value.wrappedValue + delta, 0), 1)
            }
    }
}
