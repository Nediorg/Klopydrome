import AppKit
import Foundation

@MainActor
final class ScrollGate {
    static let shared = ScrollGate()

    static let scrollDidStart = Notification.Name("ScrollGateDidStart")
    static let scrollDidEnd = Notification.Name("ScrollGateDidEnd")

    private(set) var isScrolling = false
    private var resetWorkItem: DispatchWorkItem?
    private var monitorToken: Any?

    private init() {
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.recordScroll(event)
            return event
        }
    }

    deinit {
        if let monitorToken {
            NSEvent.removeMonitor(monitorToken)
        }
    }

    private func recordScroll(_ event: NSEvent) {
        if event.scrollingDeltaX == 0 && event.scrollingDeltaY == 0 && event.deltaX == 0 && event.deltaY == 0 {
            return
        }

        let wasScrolling = isScrolling
        isScrolling = true
        if !wasScrolling {
            NotificationCenter.default.post(name: Self.scrollDidStart, object: nil)
        }
        resetWorkItem?.cancel()

        let delay: TimeInterval = (event.phase == .ended || event.momentumPhase == .ended) ? 0.04 : 0.10
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isScrolling = false
                NotificationCenter.default.post(name: Self.scrollDidEnd, object: nil)
            }
        }
        resetWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
