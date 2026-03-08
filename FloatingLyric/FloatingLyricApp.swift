import SwiftUI

@main
struct FloatingLyricApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
        // 👇 商业级神技 1：强制系统的隐形窗口紧紧包裹住文字，解决无法移动到边缘的问题！
        .windowResizability(.contentSize)
        
        Settings {
            SettingsView()
        }
        
        // 状态栏图标我们保留，因为对于一个隐藏了图标的悬浮窗，顶部有个菜单会非常方便
        MenuBarExtra("悬浮歌词", systemImage: "music.note.list") {
            if #available(macOS 13.0, *) {
                SettingsLink { Text("⚙️ 偏好设置...") }
            } else {
                Button("⚙️ 偏好设置...") {
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
            }
            Divider()
            Button("❌ 退出应用") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
