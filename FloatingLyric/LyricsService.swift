import Foundation

struct LyricFetchResult: Sendable {
    let lrc: String
    let source: String
}

/// 多源歌词检索引擎：LRCLIB 精确 -> LRCLIB 模糊 -> 网易云音乐 -> 酷狗音乐
/// 显式 nonisolated，所有网络与 JSON 解析均在后台并发执行
nonisolated final class LyricsService: Sendable {
    static let shared = LyricsService()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        return URLSession(configuration: config)
    }()

    func fetchSyncedLyrics(title: String, artist: String, duration: Double) async -> LyricFetchResult? {
        let cleanTitle = normalizeTitle(title)
        let cleanArtist = normalizeArtist(artist)
        let simpTitle = toSimplifiedChinese(cleanTitle)
        let simpArtist = toSimplifiedChinese(cleanArtist)

        // 1. LRCLIB 精确匹配（欧美、国际曲库命中率最高）
        if let lrc = await fetchFromLRCLibExact(title: cleanTitle, artist: cleanArtist, duration: duration) {
            return LyricFetchResult(lrc: lrc, source: "LRCLIB")
        }
        if Task.isCancelled { return nil }

        // 2. LRCLIB 模糊搜索（带时长匹配）
        if let lrc = await fetchFromLRCLibSearch(title: cleanTitle, artist: cleanArtist, duration: duration) {
            return LyricFetchResult(lrc: lrc, source: "LRCLIB")
        }
        if (simpTitle != cleanTitle || simpArtist != cleanArtist), !Task.isCancelled {
            if let lrc = await fetchFromLRCLibSearch(title: simpTitle, artist: simpArtist, duration: duration) {
                return LyricFetchResult(lrc: lrc, source: "LRCLIB")
            }
        }
        if Task.isCancelled { return nil }

        // 3. 网易云音乐（华语、日韩、OST、独立音乐覆盖极全）
        if let lrc = await fetchFromNetEase(title: simpTitle, artist: simpArtist, duration: duration) {
            return LyricFetchResult(lrc: lrc, source: "网易云音乐")
        }
        if Task.isCancelled { return nil }

        // 4. 酷狗音乐（补充兜底，华语老歌、翻唱、Live 命中率很高）
        if let lrc = await fetchFromKugou(title: simpTitle, artist: simpArtist, duration: duration) {
            return LyricFetchResult(lrc: lrc, source: "酷狗音乐")
        }

        return nil
    }

    // MARK: - 1 & 2. LRCLIB

    private func fetchFromLRCLibExact(title: String, artist: String, duration: Double) async -> String? {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items = [
            URLQueryItem(name: "artist_name", value: artist),
            URLQueryItem(name: "track_name", value: title)
        ]
        if duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }

        guard let data = await requestData(url: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lrc = json["syncedLyrics"] as? String,
              hasSyncedTimestamps(lrc) else {
            return nil
        }
        return lrc
    }

    private func fetchFromLRCLibSearch(title: String, artist: String, duration: Double) async -> String? {
        let query = artist.isEmpty ? title : "\(artist) \(title)"
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return nil }

        guard let data = await requestData(url: url),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }

        let validCandidates = items.compactMap { item -> (lrc: String, score: Double)? in
            guard let lrc = item["syncedLyrics"] as? String, hasSyncedTimestamps(lrc) else {
                return nil
            }
            let candTitle = (item["trackName"] as? String) ?? ""
            let candArtist = (item["artistName"] as? String) ?? ""
            // 严格校验歌名匹配，防止搜到同专辑的其它歌曲（如搜“薛之谦 意外”命中《意外》专辑里的《丑八怪》）
            guard isTitleMatch(expected: title, candidate: candTitle) else {
                return nil
            }
            let artistPenalty: Double = (!artist.isEmpty && !isArtistMatch(expected: artist, candidate: candArtist)) ? 50.0 : 0.0
            let itemDur = (item["duration"] as? Double) ?? 0
            let durDiff = (duration > 0 && itemDur > 0) ? abs(itemDur - duration) : 10.0
            if duration > 0 && itemDur > 0 && durDiff > 25.0 {
                return nil
            }
            return (lrc, artistPenalty + durDiff)
        }

        return validCandidates.min(by: { $0.score < $1.score })?.lrc
    }

    // MARK: - 3. 网易云音乐

    private func fetchFromNetEase(title: String, artist: String, duration: Double) async -> String? {
        let query = artist.isEmpty ? title : "\(artist) \(title)"
        var searchComponents = URLComponents(string: "https://music.163.com/api/search/get/web")
        searchComponents?.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "8")
        ]
        guard let searchURL = searchComponents?.url,
              let searchData = await requestData(url: searchURL, referer: "https://music.163.com/"),
              let root = try? JSONSerialization.jsonObject(with: searchData) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]],
              !songs.isEmpty else {
            return nil
        }

        // 先按歌名匹配过滤，再按歌手匹配与时长接近度排序
        let matchedSongs = songs.compactMap { song -> (id: Int, score: Double)? in
            guard let songId = song["id"] as? Int,
                  let candTitle = song["name"] as? String,
                  isTitleMatch(expected: title, candidate: candTitle) else {
                return nil
            }
            let artists = (song["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            let candArtist = artists.joined(separator: " ")
            let artistPenalty: Double = (!artist.isEmpty && !isArtistMatch(expected: artist, candidate: candArtist)) ? 50.0 : 0.0
            let songDur = ((song["duration"] as? Double) ?? 0) / 1000.0
            let durDiff = (duration > 0 && songDur > 0) ? abs(songDur - duration) : 10.0
            return (songId, artistPenalty + durDiff)
        }.sorted { $0.score < $1.score }

        for candidate in matchedSongs.prefix(3) {
            if Task.isCancelled { return nil }

            var lyricComponents = URLComponents(string: "https://music.163.com/api/song/lyric")
            lyricComponents?.queryItems = [
                URLQueryItem(name: "id", value: String(candidate.id)),
                URLQueryItem(name: "lv", value: "1"),
                URLQueryItem(name: "tv", value: "1")
            ]
            guard let lyricURL = lyricComponents?.url,
                  let lyricData = await requestData(url: lyricURL, referer: "https://music.163.com/"),
                  let lyricRoot = try? JSONSerialization.jsonObject(with: lyricData) as? [String: Any],
                  let lrcObj = lyricRoot["lrc"] as? [String: Any],
                  let lrcText = lrcObj["lyric"] as? String,
                  hasSyncedTimestamps(lrcText) else {
                continue
            }
            return lrcText
        }

        return nil
    }

    // MARK: - 4. 酷狗音乐

    private func fetchFromKugou(title: String, artist: String, duration: Double) async -> String? {
        let keyword = artist.isEmpty ? title : "\(artist)-\(title)"
        var searchComponents = URLComponents(string: "https://lyrics.kugou.com/search")
        var queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "keyword", value: keyword)
        ]
        if duration > 0 {
            queryItems.append(URLQueryItem(name: "duration", value: String(Int(duration * 1000))))
        }
        searchComponents?.queryItems = queryItems

        guard let searchURL = searchComponents?.url,
              let searchData = await requestData(url: searchURL),
              let root = try? JSONSerialization.jsonObject(with: searchData) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              !candidates.isEmpty else {
            return nil
        }

        let matchedCandidates = candidates.filter { cand in
            let candTitle = (cand["song"] as? String) ?? ""
            return isTitleMatch(expected: title, candidate: candTitle)
        }

        for candidate in matchedCandidates.prefix(2) {
            if Task.isCancelled { return nil }
            guard let id = candidate["id"] as? String,
                  let accesskey = candidate["accesskey"] as? String else {
                continue
            }

            var downloadComponents = URLComponents(string: "https://lyrics.kugou.com/download")
            downloadComponents?.queryItems = [
                URLQueryItem(name: "ver", value: "1"),
                URLQueryItem(name: "client", value: "pc"),
                URLQueryItem(name: "id", value: id),
                URLQueryItem(name: "accesskey", value: accesskey),
                URLQueryItem(name: "fmt", value: "lrc"),
                URLQueryItem(name: "charset", value: "utf8")
            ]

            guard let downloadURL = downloadComponents?.url,
                  let downloadData = await requestData(url: downloadURL),
                  let dlRoot = try? JSONSerialization.jsonObject(with: downloadData) as? [String: Any],
                  let base64Content = dlRoot["content"] as? String,
                  let rawData = Data(base64Encoded: base64Content),
                  var lrcText = String(data: rawData, encoding: .utf8) else {
                continue
            }

            // 去除可能存在的 UTF-8 BOM
            if lrcText.hasPrefix("\u{FEFF}") {
                lrcText.removeFirst()
            }
            if hasSyncedTimestamps(lrcText) {
                return lrcText
            }
        }

        return nil
    }

    // MARK: - 网络与文本清洗工具

    private func requestData(url: URL, referer: String? = nil) async -> Data? {
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        if let referer = referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    private func hasSyncedTimestamps(_ text: String) -> Bool {
        text.range(of: #"\[\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?\]"#, options: .regularExpression) != nil
    }

    /// 清洗歌名中的括弧附加信息（如 (Live)、(Remastered)、（电影主题曲）、[Explicit] 等）
    func normalizeTitle(_ raw: String) -> String {
        var s = raw
        // 移除括号内附加信息，但保留原字符串非空
        let bracketPatterns = [
            #"\s*[\(\（\[【][^)\）\]】]*[\)\）\]】]"#
        ]
        for pattern in bracketPatterns {
            let stripped = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            if !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                s = stripped
            }
        }
        let suffixCutters = [" - ", " feat.", " ft."]
        for cutter in suffixCutters {
            if let range = s.range(of: cutter, options: .caseInsensitive) {
                let prefix = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty {
                    s = prefix
                }
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 清洗歌手名（取主唱，去掉合唱拼接符号）
    func normalizeArtist(_ raw: String) -> String {
        var s = raw
        let splitters = [" & ", " / ", "/", ",", "、", " feat.", " ft.", " x ", " × "]
        for splitter in splitters {
            if let range = s.range(of: splitter, options: .caseInsensitive) {
                let prefix = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty {
                    s = prefix
                }
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 繁体转简体（系统内置转换，提升华语曲库检索命中率）
    private func toSimplifiedChinese(_ text: String) -> String {
        text.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? text
    }

    /// 归一化字符串用于严格比对（繁转简、去括号、去标点空格、小写）
    private func comparableKey(_ text: String) -> String {
        let normalized = toSimplifiedChinese(normalizeTitle(text)).lowercased()
        let allowed = normalized.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(allowed))
    }

    private func isTitleMatch(expected: String, candidate: String) -> Bool {
        let exp = comparableKey(expected)
        let cand = comparableKey(candidate)
        guard !exp.isEmpty && !cand.isEmpty else { return false }
        if exp == cand { return true }
        // 允许极轻微后缀差异（如副标题），但拒绝完全无关的歌名
        if cand.contains(exp) && cand.count <= exp.count + 4 { return true }
        if exp.contains(cand) && exp.count <= cand.count + 4 { return true }
        return false
    }

    private func isArtistMatch(expected: String, candidate: String) -> Bool {
        let exp = comparableKey(expected)
        let cand = comparableKey(candidate)
        guard !exp.isEmpty && !cand.isEmpty else { return true }
        return cand.contains(exp) || exp.contains(cand)
    }
}
