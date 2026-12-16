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
    private let centerXKey = "lyricPanelCenterX"
    private let originXKey = "lyricPanelOriginX"
    private let originYKey = "lyricPanelOriginY"
    private let hasSavedOriginKey = "lyricPanelHasSavedOrigin"

    private var savedCenterX: CGFloat?
    private var savedOriginY: CGFloat?
    private var isAdjustingFrame = false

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

        let initialRect = NSRect(x: 0, y: 0, width: 320, height: 80)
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

    // MARK: - 位置记忆（按水平中心锚定，窗口随歌词伸缩时不左右跳动）与屏幕边界保护

    private func restoreOrCenterPosition() {
        guard let panel = panel else { return }
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: hasSavedOriginKey) {
            let y = CGFloat(defaults.double(forKey: originYKey))
            let centerX: CGFloat
            if defaults.object(forKey: centerXKey) != nil {
                centerX = CGFloat(defaults.double(forKey: centerXKey))
            } else {
                // 兼容旧版仅保存 originX 的配置
                centerX = CGFloat(defaults.double(forKey: originXKey)) + 410.0
            }
            let targetOrigin = NSPoint(x: centerX - panel.frame.width / 2.0, y: y)
            let clampedOrigin = clampOriginToVisibleScreens(targetOrigin, size: panel.frame.size)
            setPanelOriginProgrammatically(clampedOrigin)
            savedCenterX = clampedOrigin.x + panel.frame.width / 2.0
            savedOriginY = clampedOrigin.y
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
        setPanelOriginProgrammatically(NSPoint(x: x, y: y))
        savedCenterX = visibleFrame.midX
        savedOriginY = y
    }

    private func setPanelOriginProgrammatically(_ origin: NSPoint) {
        guard let panel = panel else { return }
        isAdjustingFrame = true
        panel.setFrameOrigin(origin)
        isAdjustingFrame = false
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
        guard !isAdjustingFrame, let panel = panel else { return }
        let frame = panel.frame
        let centerX = frame.midX
        let originY = frame.origin.y
        savedCenterX = centerX
        savedOriginY = originY

        let defaults = UserDefaults.standard
        defaults.set(Double(centerX), forKey: centerXKey)
        defaults.set(Double(frame.origin.x), forKey: originXKey)
        defaults.set(Double(originY), forKey: originYKey)
        defaults.set(true, forKey: hasSavedOriginKey)
    }

    func windowDidResize(_ notification: Notification) {
        guard !isAdjustingFrame, let panel = panel,
              let centerX = savedCenterX,
              let originY = savedOriginY else { return }
        // 歌词长短或字号变化引起窗口尺寸自适应时，保持水平中心锚点不动
        let newOrigin = NSPoint(x: centerX - panel.frame.width / 2.0, y: originY)
        if abs(panel.frame.origin.x - newOrigin.x) > 0.5 || abs(panel.frame.origin.y - newOrigin.y) > 0.5 {
            setPanelOriginProgrammatically(newOrigin)
        }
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
