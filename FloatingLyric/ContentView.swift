import SwiftUI

struct ContentView: View {
    @ObservedObject var musicManager: MusicManager

    @AppStorage("lineCount") private var lineCount: Int = 2
    @AppStorage("lyricColor") private var lyricColor: String = "White"
    @AppStorage("fontSize") private var fontSize: Double = 28.0
    @AppStorage("showStroke") private var showStroke: Bool = false
    @AppStorage("isClickThrough") private var isClickThrough: Bool = false
    @AppStorage("convertToSimplified") private var convertToSimplified: Bool = true
    @AppStorage("maxLyricWidth") private var maxLyricWidth: Double = 900.0

    @State private var isHovering: Bool = false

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
        VStack(spacing: 6) {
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
        // 紧贴歌词文字本身的最小内边距，窗口随字号和句长自动伸缩，不再占用大片透明点击区
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            // 未锁定时，鼠标移入显示完整的半透明圆角边框提示实际范围；移开后恢复完全透明
            // 使用 strokeBorder 向内描边并预留外边距，避免被窗口边缘裁切缺边
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovering && !isClickThrough ? Color.black.opacity(0.22) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isHovering && !isClickThrough ? Color.white.opacity(0.45) : Color.clear,
                            lineWidth: 1.5
                        )
                )
        )
        .padding(3)
        .animation(.easeInOut(duration: 0.18), value: isHovering)
        .onHover { hovering in
            isHovering = hovering
        }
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
        let nsWeight: NSFont.Weight = (weight == .bold) ? .bold : .medium
        let font = NSFont.systemFont(ofSize: size, weight: nsWeight)
        let maxLineWidth = displayText
            .components(separatedBy: .newlines)
            .map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
            .max() ?? 0
        let limit = CGFloat(maxLyricWidth)
        let needsWrap = maxLineWidth + 8 > limit

        let baseText = Text(displayText)
            .font(.system(size: size, weight: weight))
            .foregroundColor(themeColor.opacity(opacity))
            .multilineTextAlignment(.center)
            .lineLimit(needsWrap ? 3 : nil)
            .frame(width: needsWrap ? limit : nil)
            .fixedSize(horizontal: !needsWrap, vertical: true)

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
