import Foundation

/// 从原始 JSON 文本里抠字段和直链：平台字段结构经常变，按文本找比按结构解析稳。
enum Extract {
    static func unescape(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: "\\u0026", with: "&")
        text = text.replacingOccurrences(of: "\\u002F", with: "/")
        text = text.replacingOccurrences(of: "\\u003D", with: "=")
        text = text.replacingOccurrences(of: "\\u003A", with: ":")
        text = text.replacingOccurrences(of: "\\/", with: "/")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: "\\n", with: " ")
        return text
    }

    static func jsonString(_ key: String, in text: String) -> String? {
        let pattern = "\"\(key)\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.){0,4000})\""
        guard let raw = TextUtil.firstGroup(pattern, in: text) else { return nil }
        let decoded = unescape(raw)
        return decoded.isEmpty ? nil : decoded
    }

    static func jsonInt(_ key: String, in text: String) -> Int? {
        guard let raw = TextUtil.firstGroup("\"\(key)\"\\s*:\\s*(\\d{1,12})", in: text) else { return nil }
        return Int(raw)
    }

    /// 视频直链：抖音 douyinvod / snssdk play，快手 kwimgs / kwaicdn，小红书 sns-video
    static func mediaURLs(in text: String) -> [String] {
        let decoded = unescape(text)
        let pattern = "https://[A-Za-z0-9\\-._~:/?=&#%+,;@!$'()*\\[\\]]+"
        var hits: [String] = []
        for raw in TextUtil.allMatches(pattern, in: decoded) {
            let lower = raw.lowercased()
            let isMedia = lower.contains(".mp4") || lower.contains("douyinvod") || lower.contains("snssdk.com/aweme/v1/play")
                || lower.contains("kwaicdn") || lower.contains("kwimgs")
            guard isMedia else { continue }
            if lower.contains("avatar") || lower.contains("uhead") || lower.contains("/obj/") { continue }
            if hits.contains(raw) { continue }
            hits.append(raw)
        }
        return hits
    }

    static func imageURLs(in text: String, hosts: [String]) -> [String] {
        let decoded = unescape(text)
        let pattern = "https://[A-Za-z0-9\\-._~:/?=&#%+,;@!$'()*\\[\\]]+"
        var hits: [String] = []
        for raw in TextUtil.allMatches(pattern, in: decoded) {
            let lower = raw.lowercased()
            guard hosts.contains(where: { lower.contains($0) }) else { continue }
            guard lower.contains(".jpg") || lower.contains(".jpeg") || lower.contains(".png") || lower.contains(".webp") else { continue }
            if lower.contains("uhead") || lower.contains("avatar") || lower.contains("headurl") || lower.contains("/icon/") { continue }
            if lower.contains("cover") { continue }
            if hits.contains(raw) { continue }
            hits.append(raw)
        }
        return hits
    }

    /// 图片去重键：去掉查询串和 ~tplv 之后的处理参数，同一张图不同 CDN 只算一张
    static func imageKey(_ raw: String) -> String {
        var text = raw
        if let mark = text.firstIndex(of: "?") { text = String(text[..<mark]) }
        let tail = text.split(separator: "/").last.map(String.init) ?? text
        if let tilde = tail.firstIndex(of: "~") { return String(tail[..<tilde]) }
        return tail
    }

    static func uniqueImages(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in list {
            let key = imageKey(raw)
            if seen.contains(key) { continue }
            seen.insert(key)
            result.append(raw)
        }
        return result
    }

    /// 抖音 play_addr 里的 uri（没有直链时用官方播放接口兜底）
    static func douyinVideoID(in text: String) -> String? {
        if let uri = jsonString("uri", in: text), uri.hasPrefix("v0") || uri.hasPrefix("v1") {
            return uri
        }
        return nil
    }

    static func douyinPlayURL(uri: String) -> URL? {
        TextUtil.url("https://aweme.snssdk.com/aweme/v1/play/?video_id=\(uri)&ratio=1080p&line=0")
    }
}

extension Extract {
    /// 抖音图文 / 实况：images[] 里每项有 url_list，实况还带 video.play_addr
    static func douyinImages(in text: String) -> [(image: String, video: String?)] {
        guard let start = text.range(of: "\"images\":[") else { return [] }
        let tail = text[start.upperBound...]
        var depth = 1
        var inString = false
        var escaped = false
        var end: String.Index?
        var index = tail.startIndex
        while index < tail.endIndex {
            let char = tail[index]
            if escaped {
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else if char == "\"" {
                inString.toggle()
            } else if !inString {
                if char == "[" {
                    depth += 1
                } else if char == "]" {
                    depth -= 1
                    if depth == 0 {
                        end = index
                        break
                    }
                }
            }
            index = tail.index(after: index)
        }
        guard let end else { return [] }
        let arrayText = "[" + String(tail[tail.startIndex..<end]) + "]"
        guard let data = arrayText.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }

        var result: [(String, String?)] = []
        for item in list {
            var image: String?
            if let urls = item["url_list"] as? [String] {
                image = urls.last ?? urls.first
            }
            if image == nil, let urls = item["download_url_list"] as? [String] {
                image = urls.last ?? urls.first
            }
            guard let image else { continue }

            var video: String?
            if let videoBlock = item["video"] as? [String: Any],
               let play = videoBlock["play_addr"] as? [String: Any],
               let urls = play["url_list"] as? [String],
               let raw = urls.first {
                video = unescape(raw)
            }
            if video == nil {
                video = videoValue(play: item)
            }
            result.append((unescape(image), video.map(unescape)))
        }
        return result
    }

    private static func videoValue(play item: [String: Any]) -> String? {
        guard let videoBlock = item["video"] as? [String: Any],
              let play = videoBlock["play_addr"] as? [String: Any],
              let uri = play["uri"] as? String else { return nil }
        return "https://aweme.snssdk.com/aweme/v1/play/?video_id=\(uri)&ratio=1080p&line=0"
    }
}
