import Foundation
import Combine
import AppKit
import CryptoKit

struct LyricLine: Identifiable, Codable {
    let id: UUID
    let time: Double
    let words: String

    init(id: UUID = UUID(), time: Double, words: String) {
        self.id = id
        self.time = time
        self.words = words
    }
}

/// 在独立后台串行队列上执行播放器检测（AppleScript -> MediaRemote -> QQ音乐辅助功能）
nonisolated private final class PlayerScriptRunner: @unchecked Sendable {
    private let appleScriptPlayers = [
        "com.apple.Music",              // Apple Music
        "com.spotify.client"            // Spotify
    ]

    private let queue = DispatchQueue(label: "com.floatinglyric.applescript", qos: .userInitiated)
    private var compiledScripts: [String: NSAppleScript] = [:]
    private let mediaRemoteReader = MediaRemoteReader()
    private let qqMusicReader = QQMusicAccessibilityReader()
    private let netEaseReader = NetEaseMusicReader()

    func fetchSnapshot(completion: @escaping @Sendable (PlaybackSnapshot) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let snapshot = self.pollPlayersSync()
            completion(snapshot)
        }
    }

    private func scriptForPlayer(_ bundleId: String) -> NSAppleScript? {
        if let cached = compiledScripts[bundleId] {
            return cached
        }
        let scriptString = """
        try
            tell application id "\(bundleId)"
                if player state is playing then
                    set tName to name of current track
                    set aName to artist of current track

                    set pTime to 0
                    try
                        set pTime to player position
                    end try

                    set tDur to 0
                    try
                        set tDur to duration of current track
                    end try

                    return "PLAYING|||" & tName & "|||" & aName & "|||" & pTime & "|||" & tDur
                end if
            end tell
        end try
        return "STOPPED"
        """
        guard let script = NSAppleScript(source: scriptString) else { return nil }
        var compileError: NSDictionary?
        script.compileAndReturnError(&compileError)
        compiledScripts[bundleId] = script
        return script
    }

    private func pollPlayersSync() -> PlaybackSnapshot {
        let runningApps = NSWorkspace.shared.runningApplications
        let runningBundles = Set(runningApps.compactMap { $0.bundleIdentifier })

        // 1. 优先使用 AppleScript（Apple Music / Spotify，精准且免辅助功能权限）
        for bundleId in appleScriptPlayers {
            guard runningBundles.contains(bundleId),
                  let scriptObject = scriptForPlayer(bundleId) else { continue }

            var error: NSDictionary?
            let output = scriptObject.executeAndReturnError(&error)

            if let resultString = output.stringValue, resultString.hasPrefix("PLAYING|||") {
                let parts = resultString.components(separatedBy: "|||")
                if parts.count == 5 {
                    let newTrackName = parts[1]
                    let newArtistName = parts[2]
                    let newTime = Double(parts[3].replacingOccurrences(of: ",", with: ".")) ?? 0.0
                    var newDuration = Double(parts[4].replacingOccurrences(of: ",", with: ".")) ?? 0.0

                    // 兼容 Spotify 返回毫秒时长的问题
                    if bundleId == "com.spotify.client" && newDuration > 10000 {
                        newDuration /= 1000.0
                    }

                    return PlaybackSnapshot(
                        isPlaying: true,
                        trackName: newTrackName,
                        artistName: newArtistName,
                        position: newTime,
                        duration: newDuration,
                        syncDate: Date(),
                        needsAccessibilityPermission: false
                    )
                }
            }
        }

        // 2. 尝试系统 MediaRemote（macOS 13.0 ~ 15.3 上可免权限支持 QQ音乐 / 网易云等所有播放器）
        if let mrSnapshot = mediaRemoteReader.fetchSnapshotSync() {
            return mrSnapshot
        }

        // 3. macOS 15.4+ 适配 QQ 音乐与网易云音乐（通过辅助功能 / 本地只读记录）
        var needsAccessibility = false

        if let qqApp = runningApps.first(where: {
            guard let id = $0.bundleIdentifier else { return false }
            return QQMusicAccessibilityReader.bundleIdentifiers.contains(id)
        }) {
            if QQMusicAccessibilityReader.isAccessibilityTrusted() {
                if let qqSnapshot = qqMusicReader.fetchSnapshotSync(pid: qqApp.processIdentifier) {
                    return qqSnapshot
                }
            } else {
                needsAccessibility = true
            }
        }

        if let netEaseApp = runningApps.first(where: { $0.bundleIdentifier == NetEaseMusicReader.bundleIdentifier }) {
            if QQMusicAccessibilityReader.isAccessibilityTrusted() {
                if let neSnapshot = netEaseReader.fetchSnapshotSync(pid: netEaseApp.processIdentifier) {
                    return neSnapshot
                }
            } else {
                needsAccessibility = true
            }
        }

        return .stopped(needsAccessibilityPermission: needsAccessibility)
    }
}

final class MusicManager: ObservableObject {
    static let shared = MusicManager()

    @Published var trackName: String = "等待播放..."
    @Published var isPlaying: Bool = false
    @Published var artistName: String = ""
    // 注意：currentTime 不使用 @Published，避免 0.1s 计时器每秒触发 10 次无意义的 SwiftUI 全量重绘导致全屏动画卡顿
    var currentTime: Double = 0.0
    @Published var lyrics: [LyricLine] = []
    @Published var currentLyricText: String = "正在搜索歌词..."
    @Published var nextLyricText: String = ""
    @Published var currentLyricSource: String = ""
    @Published var needsAccessibilityPermission: Bool = false

    private let scriptRunner = PlayerScriptRunner()

    private var calibrationTimer: DispatchSourceTimer?
    private var displayTimer: Timer?
    private var activeLyricTask: Task<Void, Never>?

    // 本地时间插值锚点，减少跨进程 IPC 频率
    private var anchorPosition: Double = 0.0
    private var anchorDate: Date = Date()
    private var currentDuration: Double = 0.0
    private var currentTrackKey: String = ""
    private var consecutiveStoppedCount: Int = 0

    // 内存缓存（带容量上限）+ 磁盘缓存
    private var lyricsCache: [String: [LyricLine]] = [:]
    private var cacheOrder: [String] = []
    private let maxMemoryCacheCount = 100

    private lazy var diskCacheDirectory: URL? = {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        // 升级为 LyricsCacheV2，自动淘汰旧版未校验歌名可能误存的错配歌词缓存
        let dir = caches.appendingPathComponent("FloatingLyric/LyricsCacheV2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        setupDistributedNotifications()
        startTimers()
        triggerImmediateSync()
    }

    deinit {
        calibrationTimer?.cancel()
        displayTimer?.invalidate()
        activeLyricTask?.cancel()
        DistributedNotificationCenter.default().removeObserver(self)
    }

    // MARK: - 定时校准 + 事件监听 + 本地插值

    private func setupDistributedNotifications() {
        let center = DistributedNotificationCenter.default()
        let notificationNames = [
            "com.apple.Music.playerInfo",
            "com.spotify.client.PlaybackStateChanged"
        ]
        for name in notificationNames {
            center.addObserver(
                self,
                selector: #selector(handlePlayerNotification),
                name: Notification.Name(name),
                object: nil
            )
        }
    }

    @objc private func handlePlayerNotification(_ notification: Notification) {
        // Apple Music / Spotify 广播通知自带曲目和播放状态，直接即时响应再触发进度校准
        if let info = notification.userInfo,
           let state = info["Player State"] as? String {
            if state == "Playing",
               let name = info["Name"] as? String, !name.isEmpty {
                let artist = (info["Artist"] as? String) ?? ""
                let totalMs = (info["Total Time"] as? Double) ?? 0.0
                let durationSec = totalMs > 1000 ? totalMs / 1000.0 : totalMs
                let newKey = "\(artist)-\(name)"
                if newKey != self.currentTrackKey {
                    self.applyPlaybackState(
                        trackName: name,
                        artistName: artist,
                        position: 0.0,
                        duration: durationSec,
                        syncDate: Date()
                    )
                }
            } else if state == "Paused" || state == "Stopped" {
                self.isPlaying = false
            }
        }
        triggerImmediateSync()
    }

    private func startTimers() {
        // 1. 使用高精度 DispatchSourceTimer 每 1.0 秒后台校准一次，不受 RunLoop 模式切换影响
        let source = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        source.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(100))
        source.setEventHandler { [weak self] in
            self?.triggerImmediateSync()
        }
        source.resume()
        calibrationTimer = source

        // 2. 每 0.1 秒在主线程做轻量级本地时间插值，加入 .common 模式确保菜单展开/后台切换时不中断
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.tickDisplayTime()
        }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
    }

    func triggerImmediateSync() {
        scriptRunner.fetchSnapshot { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.needsAccessibilityPermission != snapshot.needsAccessibilityPermission {
                    self.needsAccessibilityPermission = snapshot.needsAccessibilityPermission
                }
                if snapshot.isPlaying {
                    self.consecutiveStoppedCount = 0
                    self.applyPlaybackState(
                        trackName: snapshot.trackName,
                        artistName: snapshot.artistName,
                        position: snapshot.position,
                        duration: snapshot.duration,
                        syncDate: snapshot.syncDate
                    )
                } else if self.isPlaying {
                    // 连续 2 次确认未在播放再隐藏，防止单次 AppleEvent 瞬时超时导致全屏歌词闪烁/卡住
                    self.consecutiveStoppedCount += 1
                    if self.consecutiveStoppedCount >= 2 {
                        self.isPlaying = false
                    }
                }
            }
        }
    }

    private func tickDisplayTime() {
        guard isPlaying else { return }
        let elapsed = Date().timeIntervalSince(anchorDate)
        currentTime = max(0.0, anchorPosition + elapsed)
        updateDisplayedLyric()
    }

    private func applyPlaybackState(
        trackName newTrackName: String,
        artistName newArtistName: String,
        position newTime: Double,
        duration newDuration: Double,
        syncDate: Date
    ) {
        if !self.isPlaying {
            self.isPlaying = true
        }
        self.anchorPosition = newTime
        self.anchorDate = syncDate
        self.currentTime = newTime
        self.currentDuration = newDuration

        let newTrackKey = "\(newArtistName)-\(newTrackName)"
        if self.currentTrackKey != newTrackKey {
            self.currentTrackKey = newTrackKey
            self.trackName = newTrackName
            self.artistName = newArtistName
            self.lyrics = []
            self.currentLyricSource = ""
            self.currentLyricText = "正在搜索歌词..."
            self.nextLyricText = ""
            self.fetchLyrics(title: newTrackName, artist: newArtistName, duration: newDuration, trackKey: newTrackKey)
        } else {
            if self.trackName != newTrackName { self.trackName = newTrackName }
            if self.artistName != newArtistName { self.artistName = newArtistName }
        }

        self.updateDisplayedLyric()
    }

    private func updateDisplayedLyric() {
        guard !lyrics.isEmpty else { return }

        // 修复：当用户手动把偏移量调到 0.0 时不再错误回退到 0.4
        let userOffset = UserDefaults.standard.object(forKey: "lyricOffset") as? Double ?? 0.4
        let targetTime = currentTime + userOffset

        if let currentIndex = lyrics.lastIndex(where: { $0.time <= targetTime }) {
            let newCurrent = lyrics[currentIndex].words
            let newNext = (currentIndex + 1 < lyrics.count) ? lyrics[currentIndex + 1].words : ""
            if currentLyricText != newCurrent {
                currentLyricText = newCurrent
            }
            if nextLyricText != newNext {
                nextLyricText = newNext
            }
        } else {
            // 前奏阶段（尚未到达第一句歌词时间戳）：展示歌名与第一句预告
            let introText = artistName.isEmpty ? "♪ \(trackName)" : "♪ \(trackName) - \(artistName)"
            let firstLine = lyrics.first?.words ?? ""
            if currentLyricText != introText {
                currentLyricText = introText
            }
            if nextLyricText != firstLine {
                nextLyricText = firstLine
            }
        }
    }

    // MARK: - 歌词搜索与缓存

    func retryFetchLyrics() {
        guard !currentTrackKey.isEmpty, trackName != "等待播放..." else { return }
        removeCache(for: currentTrackKey)
        lyrics = []
        currentLyricSource = ""
        currentLyricText = "正在重新搜索歌词..."
        nextLyricText = ""
        fetchLyrics(title: trackName, artist: artistName, duration: currentDuration, trackKey: currentTrackKey)
    }

    private func fetchLyrics(title: String, artist: String, duration: Double, trackKey: String) {
        activeLyricTask?.cancel()
        activeLyricTask = nil

        if let cached = loadCache(for: trackKey) {
            self.currentLyricSource = "本地缓存"
            self.lyrics = cached
            self.updateDisplayedLyric()
            return
        }

        activeLyricTask = Task { [weak self] in
            let result = await LyricsService.shared.fetchSyncedLyrics(
                title: title,
                artist: artist,
                duration: duration
            )

            guard !Task.isCancelled else { return }

            await MainActor.run {
                guard let self = self, self.currentTrackKey == trackKey else { return }
                if let result = result {
                    self.currentLyricSource = result.source
                    self.parseLRC(result.lrc, cacheKey: trackKey)
                } else {
                    self.currentLyricSource = ""
                    self.currentLyricText = "暂无滚动歌词"
                    self.nextLyricText = ""
                }
            }
        }
    }

    // MARK: - LRC 解析（支持多时间戳 & 同时间戳双语合并）

    func parseLRC(_ lrc: String, cacheKey: String) {
        var rawEntries: [(time: Double, words: String)] = []
        let lines = lrc.components(separatedBy: .newlines)

        // 匹配 [mm:ss], [mm:ss.xx], [mm:ss.xxx]
        let pattern = #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#
        let regex = try? NSRegularExpression(pattern: pattern)

        for line in lines {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            guard let matches = regex?.matches(in: line, range: fullRange), !matches.isEmpty else {
                continue
            }

            // 歌词正文位于最后一个时间戳之后
            guard let lastMatch = matches.last else { continue }
            let textStart = lastMatch.range.location + lastMatch.range.length
            let words = nsLine.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty { continue }

            for match in matches {
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2)).replacingOccurrences(of: ":", with: ".")
                if let min = Double(minStr), let sec = Double(secStr) {
                    rawEntries.append((time: min * 60.0 + sec, words: words))
                }
            }
        }

        rawEntries.sort { $0.time < $1.time }

        // 合并相同时间戳的双语行（原文 + 翻译）
        var mergedLyrics: [LyricLine] = []
        for entry in rawEntries {
            if let last = mergedLyrics.last, abs(last.time - entry.time) < 0.05 {
                let combinedWords = "\(last.words)\n\(entry.words)"
                mergedLyrics[mergedLyrics.count - 1] = LyricLine(time: last.time, words: combinedWords)
            } else {
                mergedLyrics.append(LyricLine(time: entry.time, words: entry.words))
            }
        }

        if !mergedLyrics.isEmpty {
            saveCache(mergedLyrics, for: cacheKey)
            self.lyrics = mergedLyrics
            self.updateDisplayedLyric()
        } else {
            self.currentLyricText = "暂无滚动歌词"
            self.nextLyricText = ""
        }
    }

    // MARK: - 内存 + 磁盘缓存

    private func cacheFileURL(for key: String) -> URL? {
        guard let dir = diskCacheDirectory else { return nil }
        let digest = SHA256.hash(data: Data(key.utf8))
        let filename = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(filename).json")
    }

    private func loadCache(for key: String) -> [LyricLine]? {
        if let mem = lyricsCache[key] {
            return mem
        }
        guard let fileURL = cacheFileURL(for: key),
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([LyricLine].self, from: data),
              !decoded.isEmpty else {
            return nil
        }
        storeInMemoryCache(decoded, for: key)
        return decoded
    }

    private func saveCache(_ lines: [LyricLine], for key: String) {
        storeInMemoryCache(lines, for: key)
        if let fileURL = cacheFileURL(for: key),
           let data = try? JSONEncoder().encode(lines) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func removeCache(for key: String) {
        lyricsCache.removeValue(forKey: key)
        cacheOrder.removeAll { $0 == key }
        if let fileURL = cacheFileURL(for: key) {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func storeInMemoryCache(_ lines: [LyricLine], for key: String) {
        lyricsCache[key] = lines
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        if cacheOrder.count > maxMemoryCacheCount, let oldest = cacheOrder.first {
            cacheOrder.removeFirst()
            lyricsCache.removeValue(forKey: oldest)
        }
    }
}
