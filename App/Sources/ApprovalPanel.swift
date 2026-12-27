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
    private var hasOpened = false

    init(desk: ApprovalDesk, confirm: @escaping (ApprovalQuestion) async -> Bool) {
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
        contentView = FirstClickView(rootView: ApprovalView(desk: desk, confirm: confirm) { [weak self] height in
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
            if !hasOpened {
                await Self.waitForIcon()
            }
            opening = nil
            if !desk.pending.isEmpty {
                open()
            }
        }
    }

    private func open() {
        hasOpened = true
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

    private static func waitForIcon() async {
        var last: NSRect?
        for _ in 0..<iconAttempts {
            let frame = iconFrame(on: currentScreen)
            if frame != nil, frame == last {
                return
            }
            last = frame
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private static var currentScreen: NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private static func iconFrame(on screen: NSScreen) -> NSRect? {
        NSApp.windows
            .first { $0.className.contains("StatusBarWindow") && $0.frame.minY > 0 && screen.frame.intersects($0.frame) }?
            .frame
    }

    private static func topRightCorner() -> NSPoint {
        let screen = currentScreen
        let visible = screen.visibleFrame
        let y = visible.maxY - gap
        guard let icon = iconFrame(on: screen) else {
            return NSPoint(x: visible.maxX - margin, y: y)
        }
        let x = icon.midX + ApprovalView.width / 2
        return NSPoint(x: min(max(x, visible.minX + margin + ApprovalView.width), visible.maxX - margin), y: y)
    }
}
