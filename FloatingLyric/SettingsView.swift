import SwiftUI
import AppKit

/// 独立管理偏好设置窗口，确保在后台代理（LSUIElement）模式下左上角红点可正常关闭且不会退出主程序
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    func show() {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let settingsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        settingsWindow.title = "偏好设置"
        settingsWindow.isReleasedWhenClosed = false
        settingsWindow.delegate = self
        settingsWindow.center()
        settingsWindow.contentView = NSHostingView(rootView: SettingsView())

        self.window = settingsWindow

        NSApp.activate(ignoringOtherApps: true)
        settingsWindow.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}

struct SettingsView: View {
    @AppStorage("displayMode") private var displayMode: String = "floating"
    @AppStorage("lyricOffset") private var lyricOffset: Double = 0.4
    @AppStorage("lineCount") private var lineCount: Int = 2
    @AppStorage("lyricColor") private var lyricColor: String = "White"
    @AppStorage("fontSize") private var fontSize: Double = 28.0
    @AppStorage("maxLyricWidth") private var maxLyricWidth: Double = 900.0
    @AppStorage("showStroke") private var showStroke: Bool = false
    @AppStorage("isClickThrough") private var isClickThrough: Bool = false
    @AppStorage("convertToSimplified") private var convertToSimplified: Bool = true

    private let colors = [
        "White": "经典白",
        "Black": "雅典黑",
        "Green": "荧光绿",
        "Pink": "猛男粉",
        "Blue": "忧郁蓝"
    ]
    private let colorKeys = ["White", "Black", "Green", "Pink", "Blue"]

    var body: some View {
        Form {
            Section(header: Text("外观设置")) {
                Picker("显示模式:", selection: Binding(
                    get: { displayMode },
                    set: { newValue in
                        displayMode = newValue
                        LyricPanelController.shared.setDisplayMode(newValue)
                    }
                )) {
                    Text("桌面悬浮").tag("floating")
                    Text("顶部菜单栏").tag("menuBar")
                    Text("同时显示").tag("both")
                }
                .pickerStyle(.segmented)

                Picker("显示行数:", selection: $lineCount) {
                    Text("单行").tag(1)
                    Text("双行").tag(2)
                }
                .pickerStyle(.segmented)

                Picker("歌词颜色:", selection: $lyricColor) {
                    ForEach(colorKeys, id: \.self) { key in
                        Text(colors[key] ?? key).tag(key)
                    }
                }

                Toggle("开启重型文字描边", isOn: $showStroke)
                Toggle("歌词自动转为简体中文", isOn: $convertToSimplified)

                VStack(alignment: .leading) {
                    Text(String(format: "主歌词字号: %.0f", fontSize))
                    Slider(value: $fontSize, in: 16...64, step: 1)
                }
                .padding(.top, 4)

                VStack(alignment: .leading) {
                    Text(String(format: "最大换行宽度: %.0f px（框体自动贴合文字）", maxLyricWidth))
                    Slider(value: $maxLyricWidth, in: 400...1600, step: 20)
                }
                .padding(.top, 4)
            }

            Section(header: Text("悬浮行为")) {
                Toggle("锁定歌词位置（开启鼠标穿透）", isOn: Binding(
                    get: { isClickThrough },
                    set: { newValue in
                        isClickThrough = newValue
                        LyricPanelController.shared.setClickThrough(newValue)
                    }
                ))

                Button("重置歌词窗口位置到屏幕底部居中") {
                    LyricPanelController.shared.resetPosition()
                }
            }

            Section(header: Text("高级同步")) {
                VStack(alignment: .leading) {
                    HStack {
                        Text(String(format: "歌词提前量: %+.1f 秒", lyricOffset))
                        Spacer()
                        Button("重置") {
                            lyricOffset = 0.4
                        }
                        .controlSize(.small)
                    }
                    Slider(value: $lyricOffset, in: -2.0...2.0, step: 0.1)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 410, height: 520)
    }
}
