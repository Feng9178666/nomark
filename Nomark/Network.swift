import Foundation

enum UA {
    static let iphone = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1"
    static let web = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Safari/537.36"
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpShouldSetCookies = true
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func get(_ url: URL, ua: String) async throws -> (Data, URL) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(ua, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw ParseError.failed("网络请求失败")
        }
        return (data, response.url ?? url)
    }
}

enum TextUtil {
    static func url(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    static func firstURL(in text: String) -> URL? {
        let pattern = "https?://[A-Za-z0-9\\-._~:/?=&#%+,;@!$'()*\\[\\]]+"
        guard let raw = allMatches(pattern, in: text).first else { return nil }
        return url(raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,);'\"")))
    }

    static func firstGroup(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range)
        }
    }
}

enum HTML {
    /// 从 window.XXX = {...} 里抠出完整 JSON 对象，按括号配平，跳过字符串内的括号
    static func extractJSON(after marker: String, in text: String) -> Any? {
        guard let range = text.range(of: marker) else { return nil }
        let tail = text[range.upperBound...]
        guard let start = tail.firstIndex(where: { $0 == "{" }) else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var end: String.Index?

        var index = start
        while index < tail.endIndex {
            let char = tail[index]
            if escaped {
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else if char == "\"" {
                inString.toggle()
            } else if !inString {
                if char == "{" {
                    depth += 1
                } else if char == "}" {
                    depth -= 1
                    if depth == 0 {
                        end = index
                        break
                    }
                }
            }
            index = tail.index(after: index)
        }
        guard let end else { return nil }
        let jsonText = String(tail[start...end])
        guard let data = jsonText.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}

enum JSONPath {
    static func find(_ key: String, in value: Any) -> Any? {
        if let dict = value as? [String: Any] {
            if let found = dict[key] { return found }
            for child in dict.values {
                if let found = find(key, in: child) { return found }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let found = find(key, in: child) { return found }
            }
        }
        return nil
    }
}
