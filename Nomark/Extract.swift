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
