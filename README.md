# FloatingLyric

一款极简、轻量的 macOS 原生桌面悬浮歌词工具。纯 Swift / SwiftUI 编写，零第三方依赖，支持全屏应用与跨桌面稳定悬浮、鼠标穿透锁定以及多词库自动匹配。

![FloatingLyric 效果预览](docs/preview.png)

## 核心特性

- **全屏 & 跨桌面（Spaces）稳定跟随**：基于独立 `NSPanel` 与后台代理模式（`LSUIElement`），不占用 Dock 栏，切换桌面或进入全屏应用/全屏视频时歌词依然稳定置顶显示。
- **鼠标穿透（锁定位置）**：一键开启鼠标穿透后，悬浮歌词完全不遮挡底层窗口点击，写代码、看网页、刷视频零干扰；解锁即可自由拖动，自动记忆窗口位置。
- **三源自动搜词 + 本地缓存**：内置 **LRCLIB → 网易云音乐 → 酷狗音乐** 三级瀑布流词库，自动清洗歌名后缀并进行繁简转换与时长匹配，兼顾欧美、华语、日韩与 OST 曲库；支持多时间戳 LRC 解析与本地离线缓存。
- **丝滑动画 & 极低资源占用**：采用事件监听 + 定时校准 + 本地插值同步，大幅降低跨进程轮询开销；歌词切换带原生弹簧过渡动画，支持单/双行切换、字号、配色、描边与提前量（Offset）微调。

## 支持的播放器

- **Apple Music**（开箱即用，推荐）
- **Spotify**（开箱即用）
- **QQ 音乐**（macOS 13.0–15.3 开箱即用；macOS 15.4+ 需授予一次「辅助功能」权限，见下方说明）
- **网易云音乐**（macOS 13.0–15.3 可通过系统正在播放自动支持；macOS 15.4+ 因系统权限限制暂不支持）

> **QQ 音乐使用说明（macOS 15.4 及以上系统）**：
> 由于 QQ 音乐 Mac 版不提供 AppleScript 接口，且 macOS 15.4+ 收紧了系统媒体读取权限，首次配合 QQ 音乐使用时，请点击顶部菜单栏中的 **「授权辅助功能以支持 QQ 音乐...」**（或在 `系统设置 → 隐私与安全性 → 辅助功能` 中勾选 `FloatingLyric`），随后点击菜单栏中的 **「重新启动应用」** 即可生效。
> - 如后续更新替换了新版本 App 后仍提示需要授权，请在「辅助功能」列表中选中 `FloatingLyric`，点左下角 **`-`（减号）删除旧条目**，再点 **`+`（加号）重新添加**并重启应用。
> - 使用时请保持 QQ 音乐主窗口处于打开状态（可放在后台或其它桌面，不要点红点关闭主窗口）。

## 系统要求

- macOS 13.0（Ventura）及以上

## 安装与使用

### 方式一：下载安装包
前往 [Releases](https://github.com/B0sc01/FloatingLyric/releases) 下载最新版本，将 `FloatingLyric.app` 拖入「应用程序」文件夹即可。

> **首次打开提示“已损坏”或“无法验证开发者”怎么办？**
> 由于本项目为免费开源个人作品，未购买 Apple 开发者公证，macOS 可能会默认拦截。在终端中执行以下命令解除隔离属性后即可正常打开：
> ```bash
> xattr -cr /Applications/FloatingLyric.app
> ```
> 启动后如系统弹窗请求控制音乐播放器（Apple Events）权限，请点击「允许」。

### 方式二：源码编译
1. 克隆仓库并用 Xcode 打开 `FloatingLyric.xcodeproj`：
   ```bash
   git clone https://github.com/B0sc01/FloatingLyric.git
   ```
2. 选择 `FloatingLyric` Scheme，按 `Cmd + R` 运行，或通过 `Product → Archive` 导出应用。

## 菜单栏快捷操作

启动后应用驻留在屏幕顶部菜单栏（音符图标；锁定穿透时切换为锁形图标），支持：
- 查看当前播放曲目与命中的歌词源
- 锁定 / 解锁歌词（鼠标穿透）
- 显示 / 隐藏桌面歌词
- 快捷微调同步偏移（±0.2s / ±0.5s / 重置）
- 重新搜索当前歌词 / 重置歌词窗口位置
- 打开偏好设置（行数、颜色、字号、文字描边、同步偏移）

## 项目结构

```text
FloatingLyric/
├── FloatingLyricApp.swift      # 应用入口、菜单栏控制与代理模式初始化
├── LyricPanelController.swift  # 全屏/跨桌面 NSPanel、鼠标穿透与位置记忆
├── ContentView.swift           # 悬浮歌词视图与弹簧滚动动画
├── SettingsView.swift          # 独立偏好设置窗口与外观/同步配置
├── MusicManager.swift          # 后台播放器轮询、本地插值、LRC 解析与缓存
├── QQMusicAdapter.swift        # MediaRemote 通用读取与 QQ 音乐辅助功能适配
└── LyricsService.swift         # LRCLIB + 网易云 + 酷狗三源歌词检索引擎
```

## 路线图

- [x] V1.0 基础悬浮歌词、外观定制与 LRCLIB 词库
- [x] V1.1 全屏/跨桌面跟随、鼠标穿透、三源词库、磁盘缓存与低占用重构
- [ ] V1.2 开机自启动、全局快捷键、双语翻译歌词开关

## License

欢迎 Star、Issue 与 PR！
