import Foundation
import AppKit
import ApplicationServices
import SQLite3

/// 通用播放器状态快照
nonisolated struct PlaybackSnapshot: Sendable {
    let isPlaying: Bool
    let trackName: String
    let artistName: String
    let position: Double
    let duration: Double
    let syncDate: Date
    let needsAccessibilityPermission: Bool

    static func stopped(needsAccessibilityPermission: Bool = false) -> PlaybackSnapshot {
        PlaybackSnapshot(
            isPlaying: false,
            trackName: "",
            artistName: "",
            position: 0,
            duration: 0,
            syncDate: Date(),
            needsAccessibilityPermission: needsAccessibilityPermission
        )
    }
}

/// 1. macOS 13.0 ~ 15.3 通用系统 Now Playing 读取（在 macOS 15.4+ 上系统限制会返回空，自动回落到其他方案）
nonisolated final class MediaRemoteReader: @unchecked Sendable {
    private typealias GetNowPlayingInfoFn = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void

    private let getNowPlayingInfo: GetNowPlayingInfoFn?

    init() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
           let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") {
            self.getNowPlayingInfo = unsafeBitCast(sym, to: GetNowPlayingInfoFn.self)
        } else {
            self.getNowPlayingInfo = nil
        }
    }

    func fetchSnapshotSync() -> PlaybackSnapshot? {
        guard let fn = getNowPlayingInfo else { return nil }

        let semaphore = DispatchSemaphore(value: 0)
        var captured: PlaybackSnapshot?

        fn(DispatchQueue.global(qos: .utility)) { info in
            defer { semaphore.signal() }
            guard !info.isEmpty,
                  let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String,
                  !title.isEmpty else {
                return
            }

            let playbackRate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double) ?? 0.0
            guard playbackRate > 0.0 else { return }

            let artist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String) ?? ""
            let duration = (info["kMRMediaRemoteNowPlayingInfoDuration"] as? Double) ?? 0.0
            let baseElapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double) ?? 0.0
            let now = Date()

            var computedPosition = baseElapsed
            if let timestamp = info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date {
                let delta = now.timeIntervalSince(timestamp)
                if delta >= 0 && delta < 3600 {
                    computedPosition = baseElapsed + delta * playbackRate
                }
            }

            captured = PlaybackSnapshot(
                isPlaying: true,
                trackName: title,
                artistName: artist,
                position: max(0, computedPosition),
                duration: max(0, duration),
                syncDate: now,
                needsAccessibilityPermission: false
            )
        }

        _ = semaphore.wait(timeout: .now() + 0.4)
        return captured
    }
}

/// 2. 通过 macOS 辅助功能（AXUIElement）精准读取 QQ 音乐 Mac 版的播放状态（兼容 macOS 15.4+）
/// 实测 QQ 音乐结构：AXMainWindow -> AXDescription="播放控制栏" ->
///   - AXDescription = "歌曲名：<歌名> - 歌手名：<歌手>"
///   - AXDescription = "暂停"（正在播放） / "播放"（已暂停）
///   - AXMenuBar -> "播放控制" -> "暂停" / "播放"
nonisolated final class QQMusicAccessibilityReader: @unchecked Sendable {
    static let bundleIdentifiers: Set<String> = [
        "com.tencent.QQMusicMac",
        "com.tencent.QQMusic"
    ]

    // QQ 音乐辅助功能树未暴露进度条秒数，通过切歌/暂停状态维护本地计时器
    private var trackedKey: String = ""
    private var accumulatedPosition: Double = 0.0
    private var playStartDate: Date?
    private var wasPlaying: Bool = false

    static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func fetchSnapshotSync(pid: pid_t) -> PlaybackSnapshot? {
        guard AXIsProcessTrusted() else { return nil }

        let appElement = AXUIElementCreateApplication(pid)

        // 1. 获取主窗口（QQ 音乐的 kAXWindowsAttribute 可能为空，必须优先读 kAXMainWindowAttribute / kAXFocusedWindowAttribute）
        var candidateWindows: [AXUIElement] = []
        if let mainWin = copyAXElement(appElement, kAXMainWindowAttribute) {
            candidateWindows.append(mainWin)
        }
        if let focusedWin = copyAXElement(appElement, kAXFocusedWindowAttribute) {
            candidateWindows.append(focusedWin)
        }
        if let wins = copyAttribute(appElement, kAXWindowsAttribute) as? [AXUIElement] {
            candidateWindows.append(contentsOf: wins)
        }

        var trackName = ""
        var artistName = ""
        var isPlayingFromBar: Bool?

        for window in candidateWindows {
            guard let topChildren = copyAttribute(window, kAXChildrenAttribute) as? [AXUIElement] else {
                continue
            }
            for child in topChildren {
                let desc = (copyAttribute(child, kAXDescriptionAttribute) as? String) ?? ""
                if desc == "播放控制栏" || desc.contains("播放控制") {
                    if let barItems = copyAttribute(child, kAXChildrenAttribute) as? [AXUIElement] {
                        for item in barItems {
                            let itemDesc = (copyAttribute(item, kAXDescriptionAttribute) as? String) ?? ""
                            if itemDesc.hasPrefix("歌曲名：") || itemDesc.hasPrefix("歌曲名:") {
                                let parsed = parseSongAndArtist(itemDesc)
                                trackName = parsed.title
                                artistName = parsed.artist
                            } else if itemDesc.contains("暂停") || itemDesc.lowercased().contains("pause") {
                                isPlayingFromBar = true
                            } else if itemDesc == "播放" || itemDesc == "开始播放" || itemDesc.lowercased() == "play" {
                                isPlayingFromBar = false
                            }
                        }
                    }
                    break
                }
            }
            if !trackName.isEmpty { break }
        }

        // 2. 兜底从顶部菜单栏 "播放控制" 确认播放/暂停状态
        let isPlaying = isPlayingFromBar ?? checkMenuBarIsPlaying(appElement) ?? false

        let now = Date()
        guard !trackName.isEmpty else {
            pauseTimer(at: now)
            return nil
        }

        let newKey = "\(artistName)-\(trackName)"
        if newKey != trackedKey {
            // 检测到切歌：重置本地进度计时
            trackedKey = newKey
            accumulatedPosition = 0.0
            playStartDate = isPlaying ? now : nil
            wasPlaying = isPlaying
        } else if isPlaying && !wasPlaying {
            // 从暂停恢复播放
            playStartDate = now
            wasPlaying = true
        } else if !isPlaying && wasPlaying {
            // 从播放变为暂停
            pauseTimer(at: now)
        }

        guard isPlaying else {
            return nil
        }

        let currentPos: Double
        if let start = playStartDate {
            currentPos = accumulatedPosition + max(0, now.timeIntervalSince(start))
        } else {
            currentPos = accumulatedPosition
        }

        return PlaybackSnapshot(
            isPlaying: true,
            trackName: trackName,
            artistName: artistName,
            position: currentPos,
            duration: 0,
            syncDate: now,
            needsAccessibilityPermission: false
        )
    }

    private func pauseTimer(at now: Date) {
        if let start = playStartDate {
            accumulatedPosition += max(0, now.timeIntervalSince(start))
        }
        playStartDate = nil
        wasPlaying = false
    }

    /// 解析 "歌曲名：越来越不懂 - 歌手名：蔡健雅"
    private func parseSongAndArtist(_ raw: String) -> (title: String, artist: String) {
        var text = raw
        if text.hasPrefix("歌曲名：") {
            text.removeFirst("歌曲名：".count)
        } else if text.hasPrefix("歌曲名:") {
            text.removeFirst("歌曲名:".count)
        }

        if let range = text.range(of: " - 歌手名：") ?? text.range(of: " - 歌手名:") {
            let title = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (title, artist)
        }

        if let range = text.range(of: " - ") {
            let title = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (title, artist)
        }

        return (text.trimmingCharacters(in: .whitespacesAndNewlines), "")
    }

    private func checkMenuBarIsPlaying(_ appElement: AXUIElement) -> Bool? {
        guard let menuBar = copyAXElement(appElement, kAXMenuBarAttribute),
              let menuItems = copyAttribute(menuBar, kAXChildrenAttribute) as? [AXUIElement] else {
            return nil
        }
        for item in menuItems {
            let title = (copyAttribute(item, kAXTitleAttribute) as? String) ?? ""
            if title == "播放控制" || title == "控制" || title.lowercased() == "playback" {
                if let subMenus = copyAttribute(item, kAXChildrenAttribute) as? [AXUIElement],
                   let firstMenu = subMenus.first,
                   let subItems = copyAttribute(firstMenu, kAXChildrenAttribute) as? [AXUIElement] {
                    for sub in subItems {
                        let subTitle = (copyAttribute(sub, kAXTitleAttribute) as? String) ?? ""
                        if subTitle == "暂停" || subTitle.lowercased() == "pause" {
                            return true
                        }
                        if subTitle == "播放" || subTitle.lowercased() == "play" {
                            return false
                        }
                    }
                }
            }
        }
        return nil
    }

    private func copyAttribute(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return result == .success ? value : nil
    }

    private func copyAXElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let obj = copyAttribute(element, attribute),
              CFGetTypeID(obj) == AXUIElementGetTypeID() else {
            return nil
        }
        return (obj as! AXUIElement)
    }
}

/// 3. 网易云音乐 Mac 版（3.x CEF 客户端）适配：
/// - 通过 AXMenuBar -> "控制" -> "暂停"/"播放" 精准检测播放状态（即使关闭主窗口也能检测）
/// - 以只读方式读取本地 `sqlite_storage.sqlite3` 的 `historyTracks` 获取歌名、歌手、时长与起播毫秒时间戳
nonisolated final class NetEaseMusicReader: @unchecked Sendable {
    static let bundleIdentifier = "com.netease.163music"

    private var trackedPlaytime: Int64 = 0
    private var accumulatedPosition: Double = 0.0
    private var playStartDate: Date?
    private var wasPlaying: Bool = false

    private let dbPath: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Containers/com.netease.163music/Data/Documents/storage/sqlite_storage.sqlite3"
    }()

    func fetchSnapshotSync(pid: pid_t) -> PlaybackSnapshot? {
        guard AXIsProcessTrusted() else { return nil }

        let appElement = AXUIElementCreateApplication(pid)
        let menuIsPlaying = checkMenuBarIsPlaying(appElement)

        let now = Date()
        guard let latest = readLatestHistoryTrack() else {
            pauseTimer(at: now)
            return nil
        }

        let elapsedSinceStart = now.timeIntervalSince1970 - (Double(latest.playtime) / 1000.0)
        // 如果切到其它桌面导致菜单栏 AX 暂时返回 nil，且当前曲目仍在合理播放时长内，保持播放态不误判中断
        let isPlaying: Bool
        if let menuState = menuIsPlaying {
            isPlaying = menuState
        } else {
            isPlaying = (elapsedSinceStart >= 0 && latest.duration > 0 && elapsedSinceStart <= latest.duration)
        }

        if latest.playtime != trackedPlaytime {
            trackedPlaytime = latest.playtime
            // 利用网易云记录的精确起播毫秒时间戳计算当前进度（即使半路打开 FloatingLyric 也能对齐）
            if elapsedSinceStart >= 0 && (latest.duration <= 0 || elapsedSinceStart <= latest.duration + 5.0) {
                accumulatedPosition = elapsedSinceStart
            } else {
                accumulatedPosition = 0.0
            }
            playStartDate = isPlaying ? now : nil
            wasPlaying = isPlaying
        } else if isPlaying && !wasPlaying {
            playStartDate = now
            wasPlaying = true
        } else if !isPlaying && wasPlaying {
            pauseTimer(at: now)
        }

        guard isPlaying else { return nil }

        let currentPos: Double
        if let start = playStartDate {
            currentPos = accumulatedPosition + max(0, now.timeIntervalSince(start))
        } else {
            currentPos = accumulatedPosition
        }

        return PlaybackSnapshot(
            isPlaying: true,
            trackName: latest.title,
            artistName: latest.artist,
            position: currentPos,
            duration: latest.duration,
            syncDate: now,
            needsAccessibilityPermission: false
        )
    }

    private func pauseTimer(at now: Date) {
        if let start = playStartDate {
            accumulatedPosition += max(0, now.timeIntervalSince(start))
        }
        playStartDate = nil
        wasPlaying = false
    }

    private func readLatestHistoryTrack() -> (playtime: Int64, title: String, artist: String, duration: Double)? {
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }

        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db = db else {
            if let db = db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 300)

        let sql = "SELECT playtime, jsonStr FROM historyTracks ORDER BY playtime DESC LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        let playtime = sqlite3_column_int64(stmt, 0)
        guard let cStr = sqlite3_column_text(stmt, 1) else { return nil }
        let jsonStr = String(cString: cStr)

        guard let data = jsonStr.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json["name"] as? String,
              !title.isEmpty else {
            return nil
        }

        var artist = ""
        if let artists = json["artists"] as? [[String: Any]] {
            let names = artists.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
            artist = names.joined(separator: " / ")
        }

        let durationMs = (json["duration"] as? Double) ?? 0.0
        let durationSec = durationMs > 1000 ? durationMs / 1000.0 : durationMs

        return (playtime, title, artist, durationSec)
    }

    private func checkMenuBarIsPlaying(_ appElement: AXUIElement) -> Bool? {
        var menuBarObj: AnyObject?
        guard AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarObj) == .success,
              let menuBar = menuBarObj,
              CFGetTypeID(menuBar) == AXUIElementGetTypeID() else {
            return nil
        }

        var itemsObj: AnyObject?
        guard AXUIElementCopyAttributeValue(menuBar as! AXUIElement, kAXChildrenAttribute as CFString, &itemsObj) == .success,
              let menuItems = itemsObj as? [AXUIElement] else {
            return nil
        }

        for item in menuItems {
            var titleObj: AnyObject?
            let title = (AXUIElementCopyAttributeValue(item, kAXTitleAttribute as CFString, &titleObj) == .success)
                ? (titleObj as? String ?? "")
                : ""
            if title == "控制" || title == "播放控制" || title.lowercased() == "controls" || title.lowercased() == "playback" {
                var subMenusObj: AnyObject?
                if AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &subMenusObj) == .success,
                   let subMenus = subMenusObj as? [AXUIElement],
                   let firstMenu = subMenus.first {
                    var subItemsObj: AnyObject?
                    if AXUIElementCopyAttributeValue(firstMenu, kAXChildrenAttribute as CFString, &subItemsObj) == .success,
                       let subItems = subItemsObj as? [AXUIElement] {
                        for sub in subItems {
                            var subTitleObj: AnyObject?
                            let subTitle = (AXUIElementCopyAttributeValue(sub, kAXTitleAttribute as CFString, &subTitleObj) == .success)
                                ? (subTitleObj as? String ?? "")
                                : ""
                            if subTitle.contains("暂停") || subTitle.lowercased().contains("pause") {
                                return true
                            }
                            if subTitle == "播放" || subTitle.lowercased() == "play" {
                                return false
                            }
                        }
                    }
                }
            }
        }
        return nil
    }
}
