import AppKit
import SwiftUI

/// 专用于桌面悬浮歌词的无焦点透明面板，支持全屏应用上方显示、跨桌面跟随与鼠标穿透
final class FloatingLyricPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        hidesOnDeactivate = false
        canHide = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // 高于普通全屏窗口与状态栏的层级，确保全屏应用内始终可见且不被遮挡
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
        isMovableByWindowBackground = true
        animationBehavior = .none
    }
}

final class LyricPanelController: NSObject, NSWindowDelegate {
    static let shared = LyricPanelController()

    private var panel: FloatingLyricPanel?
    private let originXKey = "lyricPanelOriginX"
    private let originYKey = "lyricPanelOriginY"
    private let hasSavedOriginKey = "lyricPanelHasSavedOrigin"

    private var isHiddenByUser: Bool {
        UserDefaults.standard.bool(forKey: "isLyricHidden")
    }

    private var displayMode: String {
        UserDefaults.standard.string(forKey: "displayMode") ?? "floating"
    }

    private var shouldShowDesktopPanel: Bool {
        !isHiddenByUser && displayMode != "menuBar"
    }

    private var isClickThrough: Bool {
        UserDefaults.standard.bool(forKey: "isClickThrough")
    }

    func show(musicManager: MusicManager) {
        if let existingPanel = panel {
            applyInteractionState()
            applyVisibilityState()
            return
        }

        let initialRect = NSRect(x: 0, y: 0, width: 820, height: 180)
        let newPanel = FloatingLyricPanel(contentRect: initialRect)
        newPanel.delegate = self

        let rootView = ContentView(musicManager: musicManager)
        let hostingView = NSHostingView(rootView: rootView)
        if #available(macOS 13.0, *) {
            hostingView.sizingOptions = [.intrinsicContentSize]
        }
        newPanel.contentView = hostingView

        self.panel = newPanel
        restoreOrCenterPosition()
        applyInteractionState()
        applyVisibilityState()

        observeWorkspaceChanges()
    }

    func setClickThrough(_ locked: Bool) {
        UserDefaults.standard.set(locked, forKey: "isClickThrough")
        applyInteractionState()
    }

    func setHidden(_ hidden: Bool) {
        UserDefaults.standard.set(hidden, forKey: "isLyricHidden")
        applyVisibilityState()
    }

    func setDisplayMode(_ mode: String) {
        UserDefaults.standard.set(mode, forKey: "displayMode")
        applyVisibilityState()
    }

    func applyVisibilityState() {
        guard let panel = panel else { return }
        if shouldShowDesktopPanel {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    func resetPosition() {
        UserDefaults.standard.set(false, forKey: hasSavedOriginKey)
        centerNearBottomOfMainScreen()
        if shouldShowDesktopPanel {
            panel?.orderFrontRegardless()
        }
    }

    private func applyInteractionState() {
        guard let panel = panel else { return }
        let locked = isClickThrough
        panel.ignoresMouseEvents = locked
        panel.isMovableByWindowBackground = !locked
    }

    // MARK: - 位置记忆与屏幕边界保护

    private func restoreOrCenterPosition() {
        guard let panel = panel else { return }
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: hasSavedOriginKey) {
            let savedOrigin = NSPoint(
                x: defaults.double(forKey: originXKey),
                y: defaults.double(forKey: originYKey)
            )
            let clampedOrigin = clampOriginToVisibleScreens(savedOrigin, size: panel.frame.size)
            panel.setFrameOrigin(clampedOrigin)
        } else {
            centerNearBottomOfMainScreen()
        }
    }

    private func centerNearBottomOfMainScreen() {
        guard let panel = panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visibleFrame = screen.visibleFrame
        let size = panel.frame.size
        let x = visibleFrame.midX - size.width / 2.0
        let y = visibleFrame.minY + 80.0
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func clampOriginToVisibleScreens(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return origin }

        let targetRect = NSRect(origin: origin, size: size)
        // 如果窗口中心点仍在任意一块屏幕内，保持用户位置
        let center = NSPoint(x: targetRect.midX, y: targetRect.midY)
        if screens.contains(where: { $0.frame.contains(center) }) {
            return origin
        }

        // 外接屏断开等情况下，自动拉回主屏幕底部居中
        let mainVisible = (NSScreen.main ?? screens[0]).visibleFrame
        return NSPoint(
            x: mainVisible.midX - size.width / 2.0,
            y: mainVisible.minY + 80.0
        )
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel = panel else { return }
        let origin = panel.frame.origin
        let defaults = UserDefaults.standard
        defaults.set(origin.x, forKey: originXKey)
        defaults.set(origin.y, forKey: originYKey)
        defaults.set(true, forKey: hasSavedOriginKey)
    }

    // MARK: - 跨桌面 / 全屏切换 / 多屏变更保活

    private func observeWorkspaceChanges() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleActiveSpaceDidChange),
            name: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScreenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    @objc private func handleActiveSpaceDidChange() {
        guard let panel = panel, shouldShowDesktopPanel else { return }
        // 切换桌面或进入/退出全屏空间后（含动画结束后），主动置顶并强制刷新视图
        DispatchQueue.main.async {
            panel.orderFrontRegardless()
            panel.contentView?.needsDisplay = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self = self, let panel = self.panel, self.shouldShowDesktopPanel else { return }
            panel.orderFrontRegardless()
            panel.contentView?.needsDisplay = true
        }
    }

    @objc private func handleScreenParametersDidChange() {
        guard let panel = panel else { return }
        DispatchQueue.main.async {
            let clamped = self.clampOriginToVisibleScreens(panel.frame.origin, size: panel.frame.size)
            panel.setFrameOrigin(clamped)
            if self.shouldShowDesktopPanel {
                panel.orderFrontRegardless()
            }
        }
    }
}
