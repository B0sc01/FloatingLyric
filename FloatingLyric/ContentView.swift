import SwiftUI

struct ContentView: View {
    @StateObject var musicManager = MusicManager()
    
    @AppStorage("lineCount") var lineCount: Int = 2
    @AppStorage("lyricColor") var lyricColor: String = "White"
    @AppStorage("fontSize") var fontSize: Double = 28.0
    @AppStorage("showStroke") var showStroke: Bool = false
    
    var themeColor: Color {
        switch lyricColor {
        case "Green": return .green
        case "Pink": return .pink
        case "Blue": return .blue
        case "Black": return .black
        default: return .white
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            
            // --- 主歌词轨道 ---
            ZStack {
                lyricText(musicManager.currentLyricText, size: CGFloat(fontSize), weight: .bold, opacity: 1.0)
                    .id(musicManager.currentLyricText)
                    .transition(.asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .top).combined(with: .opacity)
                    ))
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.75, blendDuration: 0.1), value: musicManager.currentLyricText)
            
            // --- 副歌词轨道 ---
            if lineCount == 2 && !musicManager.nextLyricText.isEmpty {
                // 👇 给副歌词也加上同款 ZStack 滑动引擎
                ZStack {
                    lyricText(musicManager.nextLyricText, size: CGFloat(fontSize * 0.65), weight: .medium, opacity: 0.6)
                        .id(musicManager.nextLyricText)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)
                        ))
                }
                // 👇 弹簧动画参数保持一致，让它们像齿轮一样同步滚动
                .animation(.spring(response: 0.4, dampingFraction: 0.75, blendDuration: 0.1), value: musicManager.nextLyricText)
            }
        }
        .padding(20)
        .fixedSize()
        .background(Color.clear)
        .opacity(musicManager.isPlaying ? 1.0 : 0.0)
        .animation(.easeInOut(duration: 0.5), value: musicManager.isPlaying)
        .contextMenu {
            if #available(macOS 13.0, *) {
                SettingsLink { Text("⚙️ 偏好设置...") }
            } else {
                Button("⚙️ 偏好设置...") {
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
            }
            Divider()
            Button("❌ 退出应用") { NSApplication.shared.terminate(nil) }
        }
        .onAppear {
            setupWindow()
        }
        .onChange(of: fontSize) { _ in
            setupWindow()
        }
    }
    
    @ViewBuilder
    func lyricText(_ text: String, size: CGFloat, weight: Font.Weight, opacity: Double) -> some View {
        let shadowColor: Color = (lyricColor == "Black") ? .white : .black
        let baseText = Text(text)
            .font(.system(size: size, weight: weight))
            .foregroundColor(themeColor.opacity(opacity))
            .multilineTextAlignment(.center)
        
        if showStroke {
            baseText
                .shadow(color: shadowColor, radius: 1, x: 0, y: 0)
                .shadow(color: shadowColor, radius: 1, x: 0, y: 0)
                .shadow(color: shadowColor, radius: 1, x: 0, y: 0)
                .shadow(color: shadowColor.opacity(0.8), radius: 4, x: 0, y: 2)
        } else {
            baseText
                .shadow(color: .black.opacity(0.15), radius: 2, x: 0, y: 2)
        }
    }
    
    private func setupWindow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            for window in NSApplication.shared.windows {
                if window.title == "Settings" || window.title == "偏好设置" { continue }
                
                window.styleMask = [.borderless]
                window.isOpaque = false
                window.backgroundColor = .clear
                window.level = .floating
                window.hasShadow = false
                window.isMovableByWindowBackground = true
                window.collectionBehavior = [
                    .canJoinAllSpaces,
                    .stationary,
                    .ignoresCycle,
                    .fullScreenAuxiliary
                ]
            }
        }
    }
}
