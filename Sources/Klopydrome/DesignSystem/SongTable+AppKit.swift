import AppKit
import NavidromeClient
import SwiftUI

@Observable
final class RowHoverState {
    var isHovered: Bool = false
}

@MainActor
final class RowHoverManager {
    private var states: [SubsonicSong.ID: RowHoverState] = [:]
    private var currentHoveredID: SubsonicSong.ID?

    var stateCount: Int { states.count }

    func state(for id: SubsonicSong.ID) -> RowHoverState {
        if let existing = states[id] {
            return existing
        }
        let state = RowHoverState()
        states[id] = state
        return state
    }

    func prune(keeping visibleIDs: Set<SubsonicSong.ID>) {
        guard !states.isEmpty else { return }
        var keep = visibleIDs
        if let currentHoveredID {
            keep.insert(currentHoveredID)
        }
        states = states.filter { keep.contains($0.key) }
    }

    func setHovered(id: SubsonicSong.ID?) {
        guard currentHoveredID != id else { return }
        if let prev = currentHoveredID, let state = states[prev] {
            state.isHovered = false
        }
        currentHoveredID = id
        if let next = id, let state = states[next] {
            state.isHovered = true
        }
    }

    func clearHover() {
        setHovered(id: nil)
    }

    func reset() {
        clearHover()
    }
}

/// Backing NSTableView configuration: full-width rows, row height, and native
/// AppKit mouse tracking for instantaneous row-accurate hover across the entire row height
/// without per-cell SwiftUI overhead.
struct TableTweaks: NSViewRepresentable {
    let songCount: Int
    var totalCount: Int = 0
    let hoverManager: RowHoverManager
    var rowHeight: CGFloat = 22
    var onPrefetch: (() -> Void)?
    var songIDAtRow: ((Int) -> SubsonicSong.ID?)?

    func makeCoordinator() -> Coordinator {
        Coordinator(hoverManager: hoverManager)
    }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.songCount = songCount
        context.coordinator.totalCount = totalCount
        context.coordinator.rowHeight = rowHeight
        context.coordinator.onPrefetch = onPrefetch
        context.coordinator.songIDAtRow = songIDAtRow

        guard !context.coordinator.isDismantled else { return }

        let applyTweaks: (NSView, Coordinator) -> Bool = { targetView, coordinator in
            guard !coordinator.isDismantled else { return true }
            var root: NSView? = targetView
            while let currentRoot = root, Self.table(in: currentRoot) == nil { root = currentRoot.superview }
            guard let tableView = root.flatMap({ Self.table(in: $0) }) else { return false }
            if !coordinator.isAttached {
                coordinator.attach(to: tableView)
            }
            coordinator.installHeaderMenuFilterIfNeeded(on: tableView)
            if tableView.style != .inset { tableView.style = .inset }
            if tableView.rowHeight != coordinator.rowHeight { tableView.rowHeight = coordinator.rowHeight }
            return true
        }

        if context.coordinator.isAttached, let tableView = context.coordinator.attachedTableView {
            context.coordinator.installHeaderMenuFilterIfNeeded(on: tableView)
            return
        }

        if !applyTweaks(view, context.coordinator) {
            DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
                guard let view, let coordinator, !coordinator.isDismantled else { return }
                _ = applyTweaks(view, coordinator)
            }
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        coordinator.detach()
    }

    private static func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for subview in view.subviews { if let table = table(in: subview) { return table } }
        return nil
    }

    @MainActor
    final class Coordinator: NSResponder {
        var songCount: Int = 0
        var totalCount: Int = 0
        var rowHeight: CGFloat = 22
        var onPrefetch: (() -> Void)?
        var songIDAtRow: ((Int) -> SubsonicSong.ID?)?
        let hoverManager: RowHoverManager
        var isAttached: Bool { tableView != nil }
        var attachedTableView: NSTableView? { tableView }
        var isDismantled = false

        private weak var tableView: NSTableView?
        private weak var clipView: NSClipView?
        private var trackingArea: NSTrackingArea?
        private var scrollStartObserver: Any?
        private var scrollEndObserver: Any?
        private var clipViewBoundsObserver: Any?
        private var scrollDebounceWorkItem: DispatchWorkItem?
        private var isTableScrolling = false
        private var isPrefetching = false

        init(hoverManager: RowHoverManager) {
            self.hoverManager = hoverManager
            super.init()

            scrollStartObserver = NotificationCenter.default.addObserver(
                forName: ScrollGate.scrollDidStart,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.handleScrollDidStart()
            }

            scrollEndObserver = NotificationCenter.default.addObserver(
                forName: ScrollGate.scrollDidEnd,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.handleScrollDidEnd()
            }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        deinit {
            scrollDebounceWorkItem?.cancel()
            if let scrollStartObserver {
                NotificationCenter.default.removeObserver(scrollStartObserver)
            }
            if let scrollEndObserver {
                NotificationCenter.default.removeObserver(scrollEndObserver)
            }
            if let clipViewBoundsObserver {
                NotificationCenter.default.removeObserver(clipViewBoundsObserver)
            }
        }

        func attach(to tableView: NSTableView) {
            guard !isDismantled else { return }
            if let window = tableView.window {
                window.acceptsMouseMovedEvents = true
            }
            guard self.tableView !== tableView else { return }
            detach()
            self.tableView = tableView

            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            tableView.addTrackingArea(area)
            self.trackingArea = area

            if let clip = tableView.enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                clipView = clip
                clipViewBoundsObserver = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification,
                    object: clip,
                    queue: .main
                ) { [weak self] _ in
                    self?.handleClipViewBoundsDidChange()
                }
            }
        }

        func installHeaderMenuFilterIfNeeded(on tableView: NSTableView) {
            guard !isDismantled,
                  let existing = tableView.headerView,
                  !(existing is SongTableHeaderView) else { return }
            let header = SongTableHeaderView(frame: existing.frame)
            header.autoresizingMask = existing.autoresizingMask
            header.translatesAutoresizingMaskIntoConstraints = existing.translatesAutoresizingMaskIntoConstraints
            header.menu = existing.menu
            tableView.headerView = header
        }

        func detach() {
            scrollDebounceWorkItem?.cancel()
            scrollDebounceWorkItem = nil
            if let trackingArea, let tableView {
                tableView.removeTrackingArea(trackingArea)
            }
            trackingArea = nil
            tableView = nil
            if let clipViewBoundsObserver {
                NotificationCenter.default.removeObserver(clipViewBoundsObserver)
                self.clipViewBoundsObserver = nil
            }
            clipView = nil
        }

        override func mouseMoved(with event: NSEvent) {
            guard let tableView else { return }
            if let window = event.window {
                window.acceptsMouseMovedEvents = true
            }
            guard !isTableScrolling, !ScrollGate.shared.isScrolling else {
                hoverManager.clearHover()
                return
            }
            let point = tableView.convert(event.locationInWindow, from: nil)
            updateHover(at: point)
        }

        override func mouseEntered(with event: NSEvent) {
            mouseMoved(with: event)
        }

        override func mouseExited(with event: NSEvent) {
            hoverManager.clearHover()
        }

        private func updateHover(at point: NSPoint) {
            guard let tableView else { return }
            let row = tableView.row(at: point)
            let newId = (row >= 0 && row < songCount) ? songIDAtRow?(row) : nil
            hoverManager.setHovered(id: newId)
        }

        private func handleClipViewBoundsDidChange() {
            isTableScrolling = true
            hoverManager.clearHover()
            if let tableView, let clipView {
                let visible = tableView.rows(in: clipView.bounds)
                if visible.location != NSNotFound && visible.length > 0 && totalCount > songCount {
                    let maxVisible = visible.location + visible.length
                    let prefetchThreshold = max(0, songCount - 100)
                    if maxVisible >= prefetchThreshold && !isPrefetching {
                        isPrefetching = true
                        onPrefetch?()
                        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
                            self?.isPrefetching = false
                        }
                    }
                }
            }
            scrollDebounceWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.isTableScrolling = false
                self.handleScrollDidEnd()
            }
            scrollDebounceWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120), execute: item)
        }

        private func handleScrollDidStart() {
            hoverManager.clearHover()
        }

        private func handleScrollDidEnd() {
            guard !isTableScrolling, !ScrollGate.shared.isScrolling else { return }
            pruneOffscreenHoverStates()
            guard let tableView, let window = tableView.window else { return }
            let mouseLoc = window.mouseLocationOutsideOfEventStream
            let point = tableView.convert(mouseLoc, from: nil)
            guard tableView.bounds.contains(point) else {
                hoverManager.clearHover()
                return
            }
            updateHover(at: point)
        }

        private func pruneOffscreenHoverStates() {
            guard let tableView, let clipView, let songIDAtRow else { return }
            let prepared = tableView.preparedContentRect
            let rect = prepared.isEmpty ? clipView.bounds : clipView.bounds.union(prepared)
            let range = tableView.rows(in: rect)
            guard range.location != NSNotFound, range.length > 0 else {
                hoverManager.prune(keeping: [])
                return
            }
            let lower = max(0, range.location)
            let upper = min(songCount, range.location + range.length)
            guard lower < upper else { return }
            var visibleIDs = Set<SubsonicSong.ID>()
            visibleIDs.reserveCapacity(upper - lower)
            for row in lower..<upper {
                if let id = songIDAtRow(row) {
                    visibleIDs.insert(id)
                }
            }
            hoverManager.prune(keeping: visibleIDs)
        }
    }
}

final class SongTableHeaderView: NSTableHeaderView {
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else { return nil }
        Self.filterEmptyColumnItems(in: menu)
        return menu
    }

    static func filterEmptyColumnItems(in menu: NSMenu) {
        for item in menu.items where isEmptyHeaderColumnItem(item) {
            menu.removeItem(item)
        }
        while let first = menu.items.first, first.isSeparatorItem {
            menu.removeItem(first)
        }
        while let last = menu.items.last, last.isSeparatorItem {
            menu.removeItem(last)
        }
        var previousWasSeparator = false
        for item in menu.items {
            if item.isSeparatorItem {
                if previousWasSeparator {
                    menu.removeItem(item)
                }
                previousWasSeparator = true
            } else {
                previousWasSeparator = false
            }
        }
    }

    private static func isEmptyHeaderColumnItem(_ item: NSMenuItem) -> Bool {
        guard !item.isSeparatorItem else { return false }
        if let column = item.representedObject as? NSTableColumn,
           strippedMenuText(column.title).isEmpty {
            return true
        }
        return strippedMenuText(item.title).isEmpty
    }

    private static func strippedMenuText(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
