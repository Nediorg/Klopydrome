import AppKit

extension MiniPlayerPanelController {
    func clampedDetailHeight(for panel: NSPanel, side: CGFloat, currentFrame: NSRect, currentContent: NSSize) -> CGFloat {
        let visibleFrame = (panel.screen ?? NSScreen.main)?.visibleFrame
        let chromeDelta = max(0, currentFrame.height - currentContent.height)
        let maxContentHeight = min(
            panel.contentMaxSize.height,
            visibleFrame.map { max(side + MiniPlayerLayout.minimumDetailHeight, $0.height - chromeDelta) }
                ?? panel.contentMaxSize.height
        )
        return max(MiniPlayerLayout.minimumDetailHeight, min(userDetailHeight, maxContentHeight - side))
    }

    func applyResizeBounds(for panel: NSPanel, detailOpen: Bool) {
        if detailOpen {
            panel.resizeIncrements = NSSize(width: 1, height: 1)
            let maxSize = NSSize(
                width: MiniPlayerLayout.maximumCompactSide,
                height: MiniPlayerLayout.maximumCompactSide + MiniPlayerLayout.panelHeight + 200
            )
            panel.maxSize = maxSize
            panel.contentMaxSize = maxSize
        } else {
            let maxSize = NSSize(
                width: MiniPlayerLayout.maximumCompactSide,
                height: MiniPlayerLayout.maximumCompactSide
            )
            panel.maxSize = maxSize
            panel.contentMaxSize = maxSize
            panel.contentAspectRatio = NSSize(width: 1, height: 1)
        }
    }

    func syncAppearance(with theme: AppTheme?) {
        guard let panel else { return }
        switch theme {
        case .dark:
            panel.appearance = NSAppearance(named: .darkAqua)
        case .light:
            panel.appearance = NSAppearance(named: .aqua)
        case .system, nil:
            panel.appearance = nil
        }
    }
}

extension MiniPlayerPanelController: NSWindowDelegate {
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard sender.inLiveResize, !isAnimatingDetailTransition else {
            return frameSize
        }
        let requestedContentSize = sender.contentRect(
            forFrameRect: NSRect(origin: .zero, size: frameSize)
        ).size
        let currentContentSize = sender.contentView?.bounds.size ?? requestedContentSize
        guard configuredPanel != nil else {
            userCompactSide = min(
                max(MiniPlayerLayout.minimumCompactSide, requestedContentSize.width),
                MiniPlayerLayout.maximumCompactSide
            )
            return frameSize
        }
        let contentSize = MiniPlayerResizeGeometry.contentSize(
            requested: requestedContentSize,
            current: currentContentSize
        )
        userCompactSide = contentSize.width
        userDetailHeight = max(MiniPlayerLayout.minimumDetailHeight, contentSize.height - contentSize.width)
        detailHostHeightConstraint?.constant = userDetailHeight
        return sender.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel = (notification.object as? NSPanel) ?? self.panel, !isAnimatingDetailTransition else { return }
        let contentSize = panel.contentRect(forFrameRect: panel.frame).size
        let width = contentSize.width
        if width >= MiniPlayerLayout.minimumCompactSide && width <= MiniPlayerLayout.maximumCompactSide {
            userCompactSide = width
        }
        if configuredPanel != nil {
            let detailHeight = max(MiniPlayerLayout.minimumDetailHeight, contentSize.height - contentSize.width)
            if panel.inLiveResize {
                userDetailHeight = detailHeight
            }
            detailHostHeightConstraint?.constant = detailHeight
        }
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame: NSRect) -> NSRect {
        guard let screen = window.screen ?? NSScreen.main else { return defaultFrame }
        let visibleFrame = screen.visibleFrame
        let currentContentSize = window.contentView?.bounds.size
            ?? window.contentRect(forFrameRect: window.frame).size
        let chromeDelta = max(0, window.frame.height - currentContentSize.height)
        let maxVisibleContentHeight = max(
            MiniPlayerLayout.minimumCompactSide,
            min(window.contentMaxSize.height, visibleFrame.height - chromeDelta)
        )

        var targetSide = min(MiniPlayerLayout.maximumCompactSide, visibleFrame.width)
        let targetContentHeight: CGFloat
        if configuredPanel != nil {
            targetSide = min(
                targetSide,
                max(MiniPlayerLayout.minimumCompactSide, maxVisibleContentHeight - MiniPlayerLayout.minimumDetailHeight)
            )
            let currentDetailHeight = max(
                MiniPlayerLayout.minimumDetailHeight,
                currentContentSize.height - currentContentSize.width
            )
            targetContentHeight = min(targetSide + currentDetailHeight, maxVisibleContentHeight)
        } else {
            targetSide = min(targetSide, maxVisibleContentHeight)
            targetContentHeight = targetSide
        }

        let targetContentSize = NSSize(width: targetSide, height: targetContentHeight)
        let targetFrameSize = window.frameRect(forContentRect: NSRect(origin: .zero, size: targetContentSize)).size

        var originX = window.frame.minX
        var originY = window.frame.maxY - targetFrameSize.height

        if originX + targetFrameSize.width > visibleFrame.maxX {
            originX = visibleFrame.maxX - targetFrameSize.width
        }
        if originX < visibleFrame.minX {
            originX = visibleFrame.minX
        }
        if originY < visibleFrame.minY {
            originY = visibleFrame.minY
        }
        if originY + targetFrameSize.height > visibleFrame.maxY {
            originY = visibleFrame.maxY - targetFrameSize.height
        }

        return NSRect(origin: NSPoint(x: originX, y: originY), size: targetFrameSize)
    }

    func windowWillClose(_ notification: Notification) {
        resetPanelState()
    }
}
