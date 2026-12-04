import Foundation
import AppKit
import ApplicationServices

/// 通用播放器状态快照
nonisolated struct PlaybackSnapshot: Sendable {
    let isPlaying: Bool
    let trackName: String
    let artistName: String
    let position: Double
    let duration: Double
    let syncDate: Date
    let needsAccessibilityForQQMusic: Bool

    static func stopped(needsAccessibilityForQQMusic: Bool = false) -> PlaybackSnapshot {
        PlaybackSnapshot(
            isPlaying: false,
            trackName: "",
            artistName: "",
            position: 0,
            duration: 0,
            syncDate: Date(),
            needsAccessibilityForQQMusic: needsAccessibilityForQQMusic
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
                needsAccessibilityForQQMusic: false
            )
        }

        _ = semaphore.wait(timeout: .now() + 0.4)
        return captured
    }
}

/// 2. 通过 macOS 标准辅助功能（AXUIElement）读取 QQ 音乐播放栏信息（兼容 macOS 15.4+）
nonisolated final class QQMusicAccessibilityReader: @unchecked Sendable {
    static let bundleIdentifiers: Set<String> = [
        "com.tencent.QQMusicMac",
        "com.tencent.QQMusic"
    ]

    private var lastObservedPosition: Double = -1
    private var lastPositionChangeDate: Date = .distantPast
    private var lastTrackKey: String = ""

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
        guard let windows = copyAttribute(appElement, kAXWindowsAttribute) as? [AXUIElement],
              !windows.isEmpty else {
            return nil
        }

        // 遍历 QQ 音乐主窗口的辅助功能树，提取底部播放栏信息
        var foundPauseButton = false
        var foundPlayButton = false
        var currentSeconds: Double?
        var totalSeconds: Double?
        var candidateTexts: [(text: String, y: CGFloat, x: CGFloat)] = []

        for window in windows.prefix(2) {
            var queue: [(AXUIElement, Int)] = [(window, 0)]
            var visited = 0
            let maxNodes = 400

            while !queue.isEmpty && visited < maxNodes {
                let (element, depth) = queue.removeFirst()
                visited += 1

                let role = (copyAttribute(element, kAXRoleAttribute) as? String) ?? ""
                let title = (copyAttribute(element, kAXTitleAttribute) as? String) ?? ""
                let desc = (copyAttribute(element, kAXDescriptionAttribute) as? String) ?? ""
                let valueStr = (copyAttribute(element, kAXValueAttribute) as? String) ?? ""
                let help = (copyAttribute(element, kAXHelpAttribute) as? String) ?? ""

                if role == kAXButtonRole as String {
                    let combined = "\(title) \(desc) \(help)".lowercased()
                    if combined.contains("暂停") || combined.contains("pause") {
                        foundPauseButton = true
                    } else if combined == "播放" || combined.contains("播放 ") || combined.hasPrefix("播放") || combined == "play" {
                        foundPlayButton = true
                    }
                }

                // 识别时间文本，例如 "01:23 / 03:52" 或单独的 "01:23"
                let textCandidate = !valueStr.isEmpty ? valueStr : (!title.isEmpty ? title : desc)
                let trimmed = textCandidate.trimmingCharacters(in: .whitespacesAndNewlines)

                if !trimmed.isEmpty && (role == kAXStaticTextRole as String || role == kAXButtonRole as String || role == kAXTextFieldRole as String) {
                    if let pair = parseTimePair(trimmed) {
                        currentSeconds = pair.current
                        totalSeconds = pair.total
                    } else if let singleTime = parseSingleTime(trimmed) {
                        if currentSeconds == nil {
                            currentSeconds = singleTime
                        } else if totalSeconds == nil && singleTime >= (currentSeconds ?? 0) {
                            totalSeconds = singleTime
                        }
                    } else if trimmed.count >= 1 && trimmed.count <= 120 && !isNoiseLabel(trimmed) {
                        let pos = elementPosition(element)
                        candidateTexts.append((trimmed, pos.y, pos.x))
                    }
                }

                if depth < 9, let children = copyAttribute(element, kAXChildrenAttribute) as? [AXUIElement] {
                    for child in children {
                        queue.append((child, depth + 1))
                    }
                }
            }

            if currentSeconds != nil || foundPauseButton {
                break
            }
        }

        // 优先从最底部（y 最大，macOS AX 坐标系原点在左上角）的播放栏文本里提取歌名与歌手
        let bottomTexts = candidateTexts.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) > 25 {
                return lhs.y > rhs.y
            }
            return lhs.x < rhs.x
        }

        var trackName = ""
        var artistName = ""

        // 形态 A: "歌名 - 歌手" 合在一起
        if let combined = bottomTexts.prefix(12).first(where: { $0.text.contains(" - ") }) {
            let parts = combined.text.components(separatedBy: " - ")
            trackName = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.count >= 2 {
                artistName = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else if let first = bottomTexts.first {
            // 形态 B: 歌名和歌手分为相邻的两个 StaticText
            trackName = first.text
            if bottomTexts.count >= 2 {
                let second = bottomTexts[1]
                if abs(second.y - first.y) < 40 {
                    artistName = second.text
                }
            }
        }

        guard !trackName.isEmpty else { return nil }

        let pos = currentSeconds ?? 0.0
        let dur = totalSeconds ?? 0.0
        let now = Date()
        let key = "\(artistName)-\(trackName)"

        if key != lastTrackKey || abs(pos - lastObservedPosition) > 0.05 {
            lastTrackKey = key
            lastObservedPosition = pos
            lastPositionChangeDate = now
        }

        // 判定是否在播放：找到“暂停”按钮，或进度在最近 3 秒内有推进
        let isAdvancing = now.timeIntervalSince(lastPositionChangeDate) < 3.0 && pos > 0
        let isPlaying = foundPauseButton || (!foundPlayButton && isAdvancing)

        guard isPlaying else { return nil }

        return PlaybackSnapshot(
            isPlaying: true,
            trackName: trackName,
            artistName: artistName,
            position: pos,
            duration: dur,
            syncDate: now,
            needsAccessibilityForQQMusic: false
        )
    }

    private func copyAttribute(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        return result == .success ? value : nil
    }

    private func elementPosition(_ element: AXUIElement) -> CGPoint {
        guard let axVal = copyAttribute(element, kAXPositionAttribute),
              CFGetTypeID(axVal) == AXValueGetTypeID() else {
            return .zero
        }
        var point = CGPoint.zero
        AXValueGetValue(axVal as! AXValue, .cgPoint, &point)
        return point
    }

    private func parseTimePair(_ text: String) -> (current: Double, total: Double)? {
        let parts = text.components(separatedBy: "/")
        guard parts.count == 2,
              let cur = parseSingleTime(parts[0].trimmingCharacters(in: .whitespaces)),
              let tot = parseSingleTime(parts[1].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        return (cur, tot)
    }

    private func parseSingleTime(_ text: String) -> Double? {
        let pattern = #"^(\d{1,2}):(\d{2})$"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let comps = text.components(separatedBy: ":")
        guard comps.count == 2, let m = Double(comps[0]), let s = Double(comps[1]), s < 60 else {
            return nil
        }
        return m * 60.0 + s
    }

    private func isNoiseLabel(_ text: String) -> Bool {
        let exactNoise: Set<String> = [
            "标准", "HQ", "SQ", "Hi-Res", "臻品母带", "臻品全景声", "杜比全景声",
            "音效", "词", "播放列表", "顺序播放", "单曲循环", "随机播放", "心动模式",
            "下载", "评论", "更多", "我喜欢", "上一首", "下一首", "播放", "暂停",
            "搜索", "推荐", "乐馆", "视频", "雷达", "本地和下载", "最近播放"
        ]
        return exactNoise.contains(text)
    }
}
