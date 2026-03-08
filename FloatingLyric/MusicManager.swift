import Foundation
import Combine
import AppKit

struct LyricLine: Identifiable {
    let id = UUID()
    let time: Double
    let words: String
}

class MusicManager: ObservableObject {
    @Published var trackName: String = "等待播放..."
    @Published var isPlaying: Bool = false
    @Published var artistName: String = ""
    @Published var currentTime: Double = 0.0
    @Published var lyrics: [LyricLine] = []
    @Published var currentLyricText: String = "正在搜索歌词..."
    @Published var nextLyricText: String = ""

    var timer: Timer?
    private var lyricsCache: [String: [LyricLine]] = [:]

    init() {
        startPolling()
    }

    func startPolling() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            self.fetchMusicInfo()
        }
    }

    func fetchMusicInfo() {
        // 使用 Bundle ID 锁定播放器
        let supportedPlayers = [
            "com.apple.Music",              // Apple Music
            "com.netease.163music",         // 网易云音乐 (注: 较新版本可能已阉割 AppleScript 支持)
            "com.tencent.QQMusic",          // QQ音乐
            "com.spotify.client"            // Spotify
        ]
        
        var isAnyPlayerRunningAndPlaying = false
        let runningBundles = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
        
        for bundleId in supportedPlayers {
            if !runningBundles.contains(bundleId) { continue }
            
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
            
            var error: NSDictionary?
            if let scriptObject = NSAppleScript(source: scriptString) {
                let output = scriptObject.executeAndReturnError(&error)
                
                if let resultString = output.stringValue, resultString.hasPrefix("PLAYING") {
                    isAnyPlayerRunningAndPlaying = true
                    let parts = resultString.components(separatedBy: "|||")
                    
                    if parts.count == 5 {
                        let newTrackName = parts[1]
                        let newArtistName = parts[2]
                        let newTime = Double(parts[3]) ?? 0.0
                        var newDuration = Double(parts[4]) ?? 0.0
                        
                        // 兼容 Spotify 的毫秒问题
                        if bundleId == "com.spotify.client" && newDuration > 10000 {
                            newDuration /= 1000
                        }
                        
                        DispatchQueue.main.async {
                            self.isPlaying = true
                            
                            if self.trackName != newTrackName {
                                self.lyrics = []
                                self.currentLyricText = "正在搜索歌词..."
                                self.nextLyricText = ""
                                self.fetchLyrics(title: newTrackName, artist: newArtistName, duration: newDuration)
                            }
                            
                            self.trackName = newTrackName
                            self.artistName = newArtistName
                            self.currentTime = newTime
                            
                            let userOffset = UserDefaults.standard.double(forKey: "lyricOffset")
                            let targetTime = self.currentTime + (userOffset == 0.0 ? 0.4 : userOffset)
                            
                            if let currentIndex = self.lyrics.lastIndex(where: { $0.time <= targetTime }) {
                                self.currentLyricText = self.lyrics[currentIndex].words
                                if currentIndex + 1 < self.lyrics.count {
                                    self.nextLyricText = self.lyrics[currentIndex + 1].words
                                } else {
                                    self.nextLyricText = ""
                                }
                            }
                        }
                    }
                    break // 找到正在播放的软件，跳出循环
                }
            }
        }
        
        if !isAnyPlayerRunningAndPlaying {
            DispatchQueue.main.async { self.isPlaying = false }
        }
    } // 👇 之前这里漏掉了一个结束的大括号，已经补上！

    func fetchLyrics(title: String, artist: String, duration: Double) {
        let cacheKey = "\(artist)-\(title)"
        if let cachedLyrics = lyricsCache[cacheKey] {
            self.lyrics = cachedLyrics
            return
        }
        
        let cleanTitle = cleanString(title)
        let cleanArtist = cleanString(artist)
        let durationInt = Int(duration)
        
        let getUrlString = "https://lrclib.net/api/get?artist_name=\(cleanArtist)&track_name=\(cleanTitle)&duration=\(durationInt)"
        
        guard let encodedGetUrl = getUrlString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let getUrl = URL(string: encodedGetUrl) else { return }

        URLSession.shared.dataTask(with: getUrl) { data, response, error in
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let lrcText = json["syncedLyrics"] as? String {
                DispatchQueue.main.async {
                    self.parseLRC(lrcText, cacheKey: cacheKey)
                }
            } else {
                self.fallbackSearchLyrics(title: cleanTitle, artist: cleanArtist, cacheKey: cacheKey)
            }
        }.resume()
    }
    
    func fallbackSearchLyrics(title: String, artist: String, cacheKey: String) {
        let query = "\(artist) \(title)"
        let searchUrlString = "https://lrclib.net/api/search?q=\(query)"
        
        guard let encodedSearchUrl = searchUrlString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let searchUrl = URL(string: encodedSearchUrl) else { return }
              
        URLSession.shared.dataTask(with: searchUrl) { data, _, _ in
            if let data = data,
               let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                
                for item in jsonArray {
                    if let lrcText = item["syncedLyrics"] as? String, !lrcText.isEmpty {
                        DispatchQueue.main.async {
                            self.parseLRC(lrcText, cacheKey: cacheKey)
                        }
                        return
                    }
                }
            }
            
            DispatchQueue.main.async {
                self.currentLyricText = "暂无滚动歌词"
                self.nextLyricText = ""
            }
        }.resume()
    }

    // 瘦身后的文本清洗器
    func cleanString(_ str: String) -> String {
        var cleaned = str
        let stopWords = [" - ", " (feat.", " (with", " & ", ","]
        for word in stopWords {
            if let range = cleaned.range(of: word) {
                cleaned = String(cleaned[..<range.lowerBound])
            }
        }
        return cleaned.trimmingCharacters(in: .whitespaces)
    }

    func parseLRC(_ lrc: String, cacheKey: String) {
        var tempLyrics: [LyricLine] = []
        let lines = lrc.components(separatedBy: .newlines)
        
        for line in lines {
            let parts = line.components(separatedBy: "]")
            if parts.count >= 2 {
                let timeStr = parts[0].replacingOccurrences(of: "[", with: "")
                let words = parts[1].trimmingCharacters(in: .whitespaces)
                if words.isEmpty { continue }
                
                let timeParts = timeStr.components(separatedBy: ":")
                if timeParts.count == 2, let min = Double(timeParts[0]), let sec = Double(timeParts[1]) {
                    tempLyrics.append(LyricLine(time: min * 60 + sec, words: words))
                }
            }
        }
        
        let sortedLyrics = tempLyrics.sorted(by: { $0.time < $1.time })
        
        if !sortedLyrics.isEmpty {
            self.lyricsCache[cacheKey] = sortedLyrics
            self.lyrics = sortedLyrics
        } else {
            self.currentLyricText = "暂无滚动歌词"
            self.nextLyricText = ""
        }
    }
}
