import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var activityToken: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 禁用 macOS App Nap，防止后台运行时定时器被系统降频导致切歌不同步
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Keep floating desktop lyrics synchronized in real time"
        )
        // 以 Accessory（代理）模式运行：不占 Dock，且允许 NSPanel 稳定浮于全屏应用与所有桌面之上
        NSApp.setActivationPolicy(.accessory)
        LyricPanelController.shared.show(musicManager: MusicManager.shared)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }
}

@main
struct FloatingLyricApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var musicManager = MusicManager.shared

    @AppStorage("displayMode") private var displayMode: String = "floating"
    @AppStorage("isClickThrough") private var isClickThrough: Bool = false
    @AppStorage("isLyricHidden") private var isLyricHidden: Bool = false
    @AppStorage("lyricOffset") private var lyricOffset: Double = 0.4
    @AppStorage("convertToSimplified") private var convertToSimplified: Bool = true

    private var showLyricsInMenuBar: Bool {
        (displayMode == "menuBar" || displayMode == "both") && !isLyricHidden && musicManager.isPlaying
    }

    private var formattedMenuBarLyric: String {
        var raw = musicManager.currentLyricText
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if convertToSimplified {
            raw = raw.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? raw
        }

        if raw.isEmpty {
            return musicManager.trackName
        }

        let maxChars = 26
        if raw.count > maxChars {
            return String(raw.prefix(maxChars)) + "…"
        }
        return raw
    }

    var body: some Scene {
        MenuBarExtra {
            // 当前播放信息
            if musicManager.isPlaying {
                let title = musicManager.artistName.isEmpty
                    ? musicManager.trackName
                    : "\(musicManager.trackName) - \(musicManager.artistName)"
                Text(title)
                    .lineLimit(1)
                if !musicManager.currentLyricSource.isEmpty {
                    Text("歌词源: \(musicManager.currentLyricSource)")
                }
                Divider()
            } else {
                Text("未在播放")
                if musicManager.needsAccessibilityPermission {
                    Button("授权辅助功能以支持 QQ / 网易云音乐...") {
                        QQMusicAccessibilityReader.requestAccessibilityPermission()
                    }
                }
                Divider()
            }

            // 显示模式切换
            Menu("显示模式") {
                Button(displayMode == "floating" ? "✓ 桌面悬浮" : "桌面悬浮") {
                    displayMode = "floating"
                    LyricPanelController.shared.setDisplayMode("floating")
                }
                Button(displayMode == "menuBar" ? "✓ 顶部菜单栏" : "顶部菜单栏") {
                    displayMode = "menuBar"
                    LyricPanelController.shared.setDisplayMode("menuBar")
                }
                Button(displayMode == "both" ? "✓ 桌面 + 菜单栏同时显示" : "桌面 + 菜单栏同时显示") {
                    displayMode = "both"
                    LyricPanelController.shared.setDisplayMode("both")
                }
            }

            // 鼠标穿透（锁定位置，桌面悬浮相关）
            if displayMode != "menuBar" {
                Button(isClickThrough ? "解锁歌词（允许拖动）" : "锁定歌词（鼠标穿透）") {
                    let next = !isClickThrough
                    isClickThrough = next
                    LyricPanelController.shared.setClickThrough(next)
                }
            }

            // 显示/隐藏歌词
            Button(isLyricHidden ? "显示歌词" : "隐藏歌词") {
                let next = !isLyricHidden
                isLyricHidden = next
                LyricPanelController.shared.setHidden(next)
            }

            Divider()

            // 快捷同步微调
            Menu(String(format: "同步偏移 (当前 %+.1fs)", lyricOffset)) {
                Button("提前 0.5 秒 (+0.5s)") {
                    lyricOffset = min(5.0, (lyricOffset + 0.5).roundedToTenth)
                }
                Button("提前 0.2 秒 (+0.2s)") {
                    lyricOffset = min(5.0, (lyricOffset + 0.2).roundedToTenth)
                }
                Button("推迟 0.2 秒 (-0.2s)") {
                    lyricOffset = max(-5.0, (lyricOffset - 0.2).roundedToTenth)
                }
                Button("推迟 0.5 秒 (-0.5s)") {
                    lyricOffset = max(-5.0, (lyricOffset - 0.5).roundedToTenth)
                }
                Divider()
                Button("重置为默认 (0.4s)") {
                    lyricOffset = 0.4
                }
            }

            Button("重新搜索当前歌词") {
                musicManager.retryFetchLyrics()
            }
            .disabled(!musicManager.isPlaying)

            if displayMode != "menuBar" {
                Button("重置歌词窗口位置") {
                    LyricPanelController.shared.resetPosition()
                }
            }

            Divider()

            Button("偏好设置...") {
                SettingsWindowController.shared.show()
            }

            Divider()

            Button("重新启动应用") {
                relaunchApp()
            }

            Button("退出应用") {
                NSApplication.shared.terminate(nil)
            }
        } label: {
            if showLyricsInMenuBar {
                Text("♪ \(formattedMenuBarLyric)")
            } else {
                Image(systemName: isClickThrough ? "lock.fill" : "music.note.list")
            }
        }
    }

    private func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}

private extension Double {
    var roundedToTenth: Double {
        (self * 10).rounded() / 10
    }
}
