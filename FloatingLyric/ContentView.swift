import SwiftUI

struct ContentView: View {
    @ObservedObject var musicManager: MusicManager

    @AppStorage("lineCount") private var lineCount: Int = 2
    @AppStorage("lyricColor") private var lyricColor: String = "White"
    @AppStorage("fontSize") private var fontSize: Double = 28.0
    @AppStorage("showStroke") private var showStroke: Bool = false
    @AppStorage("isClickThrough") private var isClickThrough: Bool = false
    @AppStorage("convertToSimplified") private var convertToSimplified: Bool = true

    private var themeColor: Color {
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
                ZStack {
                    lyricText(musicManager.nextLyricText, size: CGFloat(fontSize * 0.65), weight: .medium, opacity: 0.65)
                        .id(musicManager.nextLyricText)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)
                        ))
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.75, blendDuration: 0.1), value: musicManager.nextLyricText)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        // 固定水平容器宽度，避免长短歌词切换时窗口左右抖动
        .frame(width: 820)
        .background(Color.clear)
        .opacity(musicManager.isPlaying ? 1.0 : 0.0)
        .animation(.easeInOut(duration: 0.4), value: musicManager.isPlaying)
        .contextMenu {
            Button(isClickThrough ? "解锁歌词（允许拖动）" : "锁定歌词（鼠标穿透）") {
                let next = !isClickThrough
                isClickThrough = next
                LyricPanelController.shared.setClickThrough(next)
            }
            Button("重新搜索当前歌词") {
                musicManager.retryFetchLyrics()
            }
            Divider()
            Button("偏好设置...") {
                SettingsWindowController.shared.show()
            }
            Divider()
            Button("退出应用") {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    @ViewBuilder
    private func lyricText(_ text: String, size: CGFloat, weight: Font.Weight, opacity: Double) -> some View {
        let displayText = convertToSimplified
            ? (text.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? text)
            : text
        let shadowColor: Color = (lyricColor == "Black") ? .white : .black
        let baseText = Text(displayText)
            .font(.system(size: size, weight: weight))
            .foregroundColor(themeColor.opacity(opacity))
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)

        if showStroke {
            baseText
                .shadow(color: shadowColor, radius: 1, x: 0, y: 0)
                .shadow(color: shadowColor, radius: 1, x: 0, y: 0)
                .shadow(color: shadowColor, radius: 1, x: 0, y: 0)
                .shadow(color: shadowColor.opacity(0.8), radius: 4, x: 0, y: 2)
        } else {
            baseText
                .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 2)
        }
    }
}
