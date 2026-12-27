import AppKit
import FitVaultMCP
import SwiftUI

final class ApprovalPanel: NSPanel {
    static let gap: CGFloat = 6
    static let margin: CGFloat = 12
    static let iconAttempts = 15

    private final class FirstClickView<Content: View>: NSHostingView<Content> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }
    }

    private let desk: ApprovalDesk
    private var anchor = NSPoint.zero
    private var opening: Task<Void, Never>?

    init(desk: ApprovalDesk) {
        self.desk = desk
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: ApprovalView.width, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .utilityWindow
        title = "FitVault"
        contentView = FirstClickView(rootView: ApprovalView(desk: desk) { [weak self] height in
            self?.fit(height)
        })
    }

    override var canBecomeKey: Bool {
        true
    }

    func present() {
        guard !isVisible, opening == nil else {
            return
        }
        opening = Task {
            for _ in 0..<Self.iconAttempts where !Self.hasIcon {
                try? await Task.sleep(for: .milliseconds(100))
            }
            opening = nil
            if !desk.pending.isEmpty {
                open()
            }
        }
    }

    private func open() {
        anchor = Self.topRightCorner()
        contentView?.layoutSubtreeIfNeeded()
        fit(contentView?.fittingSize.height ?? frame.height)
        orderFrontRegardless()
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: "FitVault has a question about an AI app",
            .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    private func fit(_ height: CGFloat) {
        guard height > 0 else {
            return
        }
        let top = isVisible ? NSPoint(x: frame.maxX, y: frame.maxY) : anchor
        setFrame(NSRect(x: top.x - ApprovalView.width, y: top.y - height, width: ApprovalView.width, height: height), display: true)
        invalidateShadow()
    }

    private static var icons: [NSWindow] {
        NSApp.windows.filter { $0.className.contains("StatusBarWindow") && $0.frame.minY > 0 }
    }

    private static var hasIcon: Bool {
        !icons.isEmpty
    }

    private static func topRightCorner() -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let y = visible.maxY - gap
        let icon = icons.first { screen.frame.intersects($0.frame) }
        guard let icon else {
            return NSPoint(x: visible.maxX - margin, y: y)
        }
        let x = icon.frame.midX + ApprovalView.width / 2
        return NSPoint(x: min(max(x, visible.minX + margin + ApprovalView.width), visible.maxX - margin), y: y)
    }
}
