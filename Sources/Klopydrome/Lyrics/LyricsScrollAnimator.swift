import SwiftUI
import AppKit
import NavidromeClient

struct LyricsLineFrameKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

struct LyricsScrollAnimator: NSViewRepresentable {
    @Binding var coordinator: LyricsScrollAnimator.Coordinator?
    var onUserScrollChange: ((Bool) -> Void)?
    var onAttach: (() -> Void)?
    var onViewportSizeChange: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = ScrollAnchorView(frame: .zero)
        view.onHierarchyChanged = { [weak coord = context.coordinator] in
            coord?.handleHierarchyChanged()
        }
        context.coordinator.hostedView = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostedView = nsView
        context.coordinator.onUserScrollChange = onUserScrollChange
        context.coordinator.onAttach = onAttach
        context.coordinator.onViewportSizeChange = onViewportSizeChange
        context.coordinator.setupScrollObserversIfNeeded()
        if coordinator !== context.coordinator {
            Task { @MainActor in coordinator = context.coordinator }
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    private final class ScrollAnchorView: NSView {
        var onHierarchyChanged: (() -> Void)?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            onHierarchyChanged?()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onHierarchyChanged?()
        }
    }

    final class Coordinator: NSObject {
        weak var hostedView: NSView?
        var onUserScrollChange: ((Bool) -> Void)?
        var onAttach: (() -> Void)?
        var onViewportSizeChange: (() -> Void)?
        var lineFrames: [Int: CGRect] = [:]

        var isAnimating: Bool { displayLink != nil || fallbackTimer != nil }

        private var displayLink: CADisplayLink?
        private var fallbackTimer: Timer?
        private var startOrigin = CGPoint.zero
        private var targetOrigin = CGPoint.zero
        private var startTime: CFTimeInterval = 0
        private var duration: TimeInterval = 0.4
        private var isObservingScroll = false
        private weak var observedClipView: NSClipView?
        private var lastViewportSize: CGSize = .zero

        var scrollView: NSScrollView? { hostedView?.enclosingScrollView }

        func handleHierarchyChanged() {
            setupScrollObserversIfNeeded()
            if scrollView != nil {
                onAttach?()
            }
        }

        func setupScrollObserversIfNeeded() {
            guard let scrollV = scrollView else { return }
            let clipView = scrollV.contentView
            if !isObservingScroll {
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(handleLiveScrollStart(_:)),
                    name: NSScrollView.willStartLiveScrollNotification,
                    object: scrollV
                )
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(handleLiveScrollEnd(_:)),
                    name: NSScrollView.didEndLiveScrollNotification,
                    object: scrollV
                )
                isObservingScroll = true
            }
            if observedClipView !== clipView {
                if let previousClip = observedClipView {
                    NotificationCenter.default.removeObserver(
                        self,
                        name: NSView.frameDidChangeNotification,
                        object: previousClip
                    )
                }
                observedClipView = clipView
                lastViewportSize = clipView.bounds.size
                clipView.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(
                    self,
                    selector: #selector(handleClipFrameDidChange(_:)),
                    name: NSView.frameDidChangeNotification,
                    object: clipView
                )
            }
        }

        @objc private func handleClipFrameDidChange(_ notification: Notification) {
            guard let clipView = observedClipView else { return }
            let size = clipView.bounds.size
            guard abs(size.width - lastViewportSize.width) > 0.5
                || abs(size.height - lastViewportSize.height) > 0.5 else { return }
            lastViewportSize = size
            onViewportSizeChange?()
        }

        @objc private func handleLiveScrollStart(_ notification: Notification) {
            stopDrivers()
            onUserScrollChange?(true)
        }

        @objc private func handleLiveScrollEnd(_ notification: Notification) {
            onUserScrollChange?(false)
        }

        func teardown() {
            NotificationCenter.default.removeObserver(
                self,
                name: NSScrollView.willStartLiveScrollNotification,
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSScrollView.didEndLiveScrollNotification,
                object: nil
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.frameDidChangeNotification,
                object: nil
            )
            isObservingScroll = false
            observedClipView = nil
            lastViewportSize = .zero
            stopDrivers()
            hostedView = nil
            onUserScrollChange = nil
            onAttach = nil
            onViewportSizeChange = nil
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            stopDrivers()
        }

        func jump(to offsetY: CGFloat) {
            guard let scrollView, let target = clampedOrigin(for: offsetY, in: scrollView) else { return }
            stopDrivers()
            guard abs(scrollView.contentView.bounds.origin.y - target.y) > 0.5 else { return }
            scrollView.contentView.setBoundsOrigin(target)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }

        func animate(to offsetY: CGFloat, duration: TimeInterval) {
            guard let scrollView, let target = clampedOrigin(for: offsetY, in: scrollView) else { return }
            let current = scrollView.contentView.bounds.origin
            guard abs(target.y - current.y) > 0.5 else { return }

            startOrigin = current
            targetOrigin = target
            startTime = 0
            self.duration = duration

            stopDrivers()
            let fallback = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                self?.driveFrame(at: CACurrentMediaTime())
            }
            RunLoop.main.add(fallback, forMode: .common)
            fallbackTimer = fallback
            if let hostedView {
                let link = hostedView.displayLink(target: self, selector: #selector(glideStep(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        }

        private func clampedOrigin(for offsetY: CGFloat, in scrollView: NSScrollView) -> NSPoint? {
            let flipped = scrollView.documentView?.isFlipped ?? true
            let clip = scrollView.contentView
            let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
            let targetY = min(max(0, offsetY), maxY)
            return NSPoint(x: 0, y: flipped ? targetY : -targetY)
        }

        @objc private func glideStep(_ link: CADisplayLink) {
            fallbackTimer?.invalidate()
            fallbackTimer = nil
            driveFrame(at: CACurrentMediaTime())
        }

        private func driveFrame(at now: CFTimeInterval) {
            guard let scrollView else {
                stopDrivers()
                return
            }
            if startTime == 0 { startTime = now }
            let elapsed = now - startTime
            let progress = min(max(elapsed / duration, 0), 1)
            let eased = Self.easeOutCubic(progress)
            let origin = CGPoint(
                x: startOrigin.x + (targetOrigin.x - startOrigin.x) * eased,
                y: startOrigin.y + (targetOrigin.y - startOrigin.y) * eased
            )
            scrollView.contentView.setBoundsOrigin(origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            if progress >= 1 {
                stopDrivers()
            }
        }

        private func stopDrivers() {
            displayLink?.invalidate()
            displayLink = nil
            fallbackTimer?.invalidate()
            fallbackTimer = nil
        }

        private static func easeOutCubic(_ progress: Double) -> Double {
            1.0 - pow(1.0 - progress, 3)
        }
    }
}
