import Foundation

enum UA {
    static let iphone = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"
    static let web = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 90
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        return URLSession(configuration: config)
    }()

    @discardableResult
    static func get(_ url: URL, ua: String = UA.iphone, referer: String? = nil, extra: [String: String] = [:]) async throws -> (Data, URL) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("text/html,application/json,application/xhtml+xml,*/*;q=0.8", forHTTPHeaderField: "Accept")
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        for (key, value) in extra {
            request.setValue(value, forHTTPHeaderField: key)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ParseError.network("没有响应")
        }
        guard (200..<400).contains(http.statusCode) else {
            throw ParseError.network("服务器返回 \(http.statusCode)")
        }
        return (data, http.url ?? url)
    }
}

enum HTML {
    /// 从 JS 赋值处截出完整 JSON 对象，做括号配对，字符串里的括号不计数。
    static func extractJSON(after marker: String, in html: String) -> Any? {
        guard let markerRange = html.range(of: marker) else { return nil }
        let rest = html[markerRange.upperBound...]
        guard let start = rest.firstIndex(where: { $0 == "{" || $0 == "[" }) else { return nil }
        let slice = rest[start...]
        var depth = 0
        var inString = false
        var escaped = false
        var end: String.Index?
        var index = slice.startIndex
        while index < slice.endIndex {
            let char = slice[index]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
            } else if char == "\"" {
                inString = true
            } else if char == "{" || char == "[" {
                depth += 1
            } else if char == "}" || char == "]" {
                depth -= 1
                if depth == 0 {
                    end = slice.index(after: index)
                    break
                }
            }
            index = slice.index(after: index)
        }
        guard let endIndex = end else { return nil }
        let text = String(slice[..<endIndex])
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// 取 <script id="RENDER_DATA"> 里的 URL 编码 JSON
    static func renderData(in html: String) -> Any? {
        guard let tagRange = html.range(of: "id=\"RENDER_DATA\"") else { return nil }
        let rest = html[tagRange.upperBound...]
        guard let open = rest.firstIndex(of: ">") else { return nil }
        let afterOpen = rest[rest.index(after: open)...]
        guard let close = afterOpen.range(of: "</script>") else { return nil }
        let raw = String(afterOpen[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decoded = raw.removingPercentEncoding, let data = decoded.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }
}

enum JSONPath {
    static func find(_ key: String, in value: Any) -> Any? {
        if let dict = value as? [String: Any] {
            if let hit = dict[key] { return hit }
            for (_, child) in dict {
                if let hit = find(key, in: child) { return hit }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let hit = find(key, in: child) { return hit }
            }
        }
        return nil
    }

    static func string(_ key: String, in value: Any) -> String? {
        find(key, in: value) as? String
    }
}

enum TextUtil {
    static func normalize(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: "\\u0026", with: "&")
        text = text.replacingOccurrences(of: "\\u002F", with: "/")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: "\\/", with: "/")
        if text.hasPrefix("http://") {
            text = "https://" + text.dropFirst("http://".count)
        }
        return text
    }

    static func url(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        let text = normalize(raw)
        guard text.hasPrefix("http") else { return nil }
        return URL(string: text)
    }

    static func firstGroup(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range)
        }
    }

    static func firstURL(in text: String) -> URL? {
        let pattern = "https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&'()*+,;=%]+"
        for raw in allMatches(pattern, in: text) {
            var candidate = raw
            while let last = candidate.unicodeScalars.last,
                  "，。、；）)】」』]>,.;".unicodeScalars.contains(last) {
                candidate.removeLast()
            }
            if let url = URL(string: candidate), let host = url.host, !host.isEmpty {
                return url
            }
        }
        return nil
    }
}
