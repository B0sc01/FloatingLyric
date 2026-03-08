import SwiftUI

struct SettingsView: View {
    @AppStorage("lyricOffset") var lyricOffset: Double = 0.4
    @AppStorage("lineCount") var lineCount: Int = 2
    @AppStorage("lyricColor") var lyricColor: String = "White"
    
    // 👇 新增：字体大小和描边开关
    @AppStorage("fontSize") var fontSize: Double = 28.0
    @AppStorage("showStroke") var showStroke: Bool = false
    
    let colors = ["White": "经典白", "Black":"雅典黑","Green": "荧光绿", "Pink": "猛男粉", "Blue": "忧郁蓝"]
    let colorKeys = ["White", "Black","Green", "Pink", "Blue"]

    var body: some View {
        Form {
            Section(header: Text("外观设置")) {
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
                
                // 👇 新增：描边开关
                Toggle("开启重型文字描边", isOn: $showStroke)
                
                // 👇 新增：字体大小调节滑块
                VStack(alignment: .leading) {
                    Text(String(format: "主歌词字号: %.0f", fontSize))
                    Slider(value: $fontSize, in: 16...64, step: 1)
                }
                .padding(.top, 5)
            }
            
            Section(header: Text("高级同步")) {
                VStack(alignment: .leading) {
                    Text(String(format: "歌词提前量: %.1f 秒", lyricOffset))
                    Slider(value: $lyricOffset, in: -2.0...2.0, step: 0.1)
                }
            }
        }
        .padding(20)
        .frame(width: 350, height: 320) // 稍微加高一点以容纳新选项
    }
}
