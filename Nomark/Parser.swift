import Foundation

struct Parser {
    static let shared = Parser()

    func parse(_ text: String) async throws -> ParseResult {
        guard let url = TextUtil.firstURL(in: text) else { throw ParseError.invalidLink }
        let host = (url.host ?? "").lowercased()
        if host.contains("douyin") {
            return try await parseDouyin(url)
        }
        if host.contains("kuaishou") || host.contains("chenzhongtech") || host.contains("kwai") || host.contains("gifshow") {
            return try await parseKuaishou(url)
        }
        if host.contains("xiaohongshu") || host.contains("xhslink") || host.contains("rednote") {
            return try await parseXHS(url)
        }
        throw ParseError.unsupported
    }

    private func resolve(_ url: URL, referer: String) async -> URL {
        if let (_, final) = try? await HTTP.get(url, ua: UA.iphone, referer: referer) {
            return final
        }
        return url
    }

    // MARK: - 抖音

    private func parseDouyin(_ url: URL) async throws -> ParseResult {
        let final = await resolve(url, referer: Platform.douyin.referer)
        var awemeID = Self.douyinID(from: final.absoluteString) ?? Self.douyinID(from: url.absoluteString)

        if awemeID == nil {
            if let (data, _) = try? await HTTP.get(final, ua: UA.iphone, referer: Platform.douyin.referer) {
                let html = String(decoding: data, as: UTF8.self)
                awemeID = TextUtil.firstGroup("\"aweme_id\"\\s*:\\s*\"(\\d{15,25})\"", in: html)
                    ?? TextUtil.firstGroup("/video/(\\d{15,25})", in: html)
            }
        }

        if let awemeID, let result = try? await douyinPage(awemeID) {
            return result
        }
        if let harvested = try? await Harvester.shared.harvest(url: final, platform: .douyin),
           let result = Self.douyin(harvest: harvested) {
            return result
        }
        throw ParseError.notFound("抖音没有返回视频地址，链接可能失效或作品已删除")
    }

    static func douyinID(from text: String) -> String? {
        let patterns = [
            "/share/video/(\\d{15,25})",
            "/video/(\\d{15,25})",
            "/share/note/(\\d{15,25})",
            "/note/(\\d{15,25})",
            "modal_id=(\\d{15,25})",
            "item_ids=(\\d{15,25})",
            "aweme_id=(\\d{15,25})"
        ]
        for pattern in patterns {
            if let hit = TextUtil.firstGroup(pattern, in: text) { return hit }
        }
        return nil
    }

    private func douyinPage(_ awemeID: String) async throws -> ParseResult {
        let pages = [
            "https://www.iesdouyin.com/share/video/\(awemeID)/",
            "https://www.iesdouyin.com/share/note/\(awemeID)/",
            "https://www.douyin.com/video/\(awemeID)"
        ]
        for page in pages {
            guard let pageURL = URL(string: page) else { continue }
            guard let (data, _) = try? await HTTP.get(pageURL, ua: UA.iphone, referer: Platform.douyin.referer) else { continue }
            let html = String(decoding: data, as: UTF8.self)
            if let json = HTML.extractJSON(after: "window._ROUTER_DATA", in: html),
               let result = try? Self.douyin(json: json) {
                return result
            }
            if let json = HTML.renderData(in: html), let result = try? Self.douyin(json: json) {
                return result
            }
        }
        throw ParseError.notFound("抖音页面里没有视频数据")
    }

    static func douyin(json: Any) throws -> ParseResult {
        let title = JSONPath.string("desc", in: json) ?? ""
        let author = JSONPath.string("nickname", in: json) ?? ""

        var assets: [MediaAsset] = []
        var cover: URL?

        if let play = JSONPath.find("play_addr", in: json) as? [String: Any] {
            let uri = play["uri"] as? String
            let list = (play["url_list"] as? [String]) ?? []
            if let asset = douyinAsset(uri: uri, list: list) {
                assets.append(asset)
            }
        }

        if let coverDict = JSONPath.find("cover", in: json) as? [String: Any],
           let list = coverDict["url_list"] as? [String],
           let first = list.first {
            cover = TextUtil.url(first)
        }

        if let images = JSONPath.find("images", in: json) as? [[String: Any]] {
            for image in images {
                guard let list = image["url_list"] as? [String], let raw = list.last else { continue }
                if let url = TextUtil.url(raw) {
                    assets.append(MediaAsset(url: url, isVideo: false))
                    if cover == nil { cover = url }
                }
            }
        }

        guard !assets.isEmpty else { throw ParseError.notFound("抖音没有给出可下载地址") }
        return ParseResult(platform: .douyin, title: title, author: author, cover: cover, assets: assets)
    }

    /// 抖音播放地址：取 playwm -> play 的无水印通道，另留 snssdk 官方播放接口做备用
    static func douyinAsset(uri: String?, list: [String]) -> MediaAsset? {
        var primary: URL?
        var alternates: [URL] = []

        for raw in list {
            let fixed = raw
                .replacingOccurrences(of: "playwm", with: "play")
                .replacingOccurrences(of: "&watermark=1", with: "&watermark=0")
                .replacingOccurrences(of: "watermark=1", with: "watermark=0")
            if let url = TextUtil.url(fixed) {
                primary = url
                break
            }
        }

        if let uri, !uri.isEmpty,
           let url = TextUtil.url("https://aweme.snssdk.com/aweme/v1/play/?video_id=\(uri)&ratio=1080p&line=0") {
            if primary == nil { primary = url } else { alternates.append(url) }
        }

        guard let primary else { return nil }
        return MediaAsset(url: primary, isVideo: true, alternates: alternates)
    }

    static func douyin(harvest: Harvested) -> ParseResult? {
        if let raw = harvest.router, let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let result = try? douyin(json: json) {
            return result
        }
        if let raw = harvest.render, let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let result = try? douyin(json: json) {
            return result
        }
        let candidates = harvest.mediaURLs(platform: .douyin)
        var urls: [URL] = []
        for raw in candidates {
            let fixed = raw
                .replacingOccurrences(of: "playwm", with: "play")
                .replacingOccurrences(of: "&watermark=1", with: "&watermark=0")
            if let url = TextUtil.url(fixed), !urls.contains(url) { urls.append(url) }
        }
        guard let first = urls.first else { return nil }
        return ParseResult(platform: .douyin, title: harvest.title, author: "",
                           cover: TextUtil.url(harvest.meta["og:image"]),
                           assets: [MediaAsset(url: first, isVideo: true, alternates: Array(urls.dropFirst()))])
    }

    // MARK: - 快手

    private func parseKuaishou(_ url: URL) async throws -> ParseResult {
        let (data, final) = try await HTTP.get(url, ua: UA.iphone, referer: Platform.kuaishou.referer)
        let html = String(decoding: data, as: UTF8.self)

        if let state = HTML.extractJSON(after: "window.INIT_STATE", in: html),
           let result = try? Self.kuaishou(state: state) {
            return result
        }
        if let result = try? Self.kuaishou(html: html) {
            return result
        }
        if let harvested = try? await Harvester.shared.harvest(url: final, platform: .kuaishou),
           let result = Self.kuaishou(harvest: harvested) {
            return result
        }
        throw ParseError.notFound("快手没有返回视频地址")
    }

    static func kuaishou(state: Any) throws -> ParseResult {
        var assets: [MediaAsset] = []

        if let list = JSONPath.find("mainMvUrls", in: state) as? [[String: Any]] {
            for item in list {
                if let raw = item["url"] as? String, let url = TextUtil.url(raw) {
                    assets.append(MediaAsset(url: url, isVideo: true))
                    break
                }
            }
        }
        if assets.isEmpty, let raw = JSONPath.find("srcNoMark", in: state) as? String, let url = TextUtil.url(raw) {
            assets.append(MediaAsset(url: url, isVideo: true))
        }
        if assets.isEmpty, let raw = JSONPath.find("photoUrl", in: state) as? String, let url = TextUtil.url(raw) {
            assets.append(MediaAsset(url: url, isVideo: true))
        }

        var cover: URL?
        if let covers = JSONPath.find("coverUrls", in: state) as? [[String: Any]],
           let raw = covers.first?["url"] as? String {
            cover = TextUtil.url(raw)
        }
        if cover == nil, let raw = JSONPath.find("coverUrl", in: state) as? String {
            cover = TextUtil.url(raw)
        }

        guard !assets.isEmpty else { throw ParseError.notFound("快手图集或视频地址为空") }

        let title = JSONPath.string("caption", in: state)
            ?? JSONPath.string("shareCaption", in: state)
            ?? ""
        let author = JSONPath.string("userName", in: state)
            ?? JSONPath.string("user_name", in: state)
            ?? ""
        return ParseResult(platform: .kuaishou, title: title, author: author, cover: cover, assets: assets)
    }

    static func kuaishou(html: String) throws -> ParseResult {
        let candidates = TextUtil.allMatches("https://[A-Za-z0-9\\-._~/]+(?:\\.mp4)[^\"\\\\\\s<>]*", in: html)
            .filter { $0.contains("kwimgs") || $0.contains("kwaicdn") || $0.contains("gifshow") }
        guard let raw = candidates.first, let url = TextUtil.url(raw) else {
            throw ParseError.notFound("快手页面里没有直链")
        }
        let title = TextUtil.firstGroup("\"caption\"\\s*:\\s*\"([^\"]{0,160})\"", in: html) ?? ""
        let author = TextUtil.firstGroup("\"userName\"\\s*:\\s*\"([^\"]{0,40})\"", in: html) ?? ""
        return ParseResult(platform: .kuaishou, title: title, author: author, cover: nil,
                           assets: [MediaAsset(url: url, isVideo: true)])
    }

    static func kuaishou(harvest: Harvested) -> ParseResult? {
        let candidates = harvest.mediaURLs(platform: .kuaishou).compactMap { TextUtil.url($0) }
        if let first = candidates.first {
            return ParseResult(platform: .kuaishou, title: harvest.title, author: "",
                               cover: TextUtil.url(harvest.meta["og:image"]),
                               assets: [MediaAsset(url: first, isVideo: true, alternates: Array(candidates.dropFirst()))])
        }
        let images = harvest.images.compactMap { TextUtil.url($0) }
        guard !images.isEmpty else { return nil }
        return ParseResult(platform: .kuaishou, title: harvest.title, author: "",
                           cover: images.first,
                           assets: images.map { MediaAsset(url: $0, isVideo: false) })
    }

    // MARK: - 小红书

    private func parseXHS(_ url: URL) async throws -> ParseResult {
        let final = await resolve(url, referer: Platform.xhs.referer)
        if let (data, _) = try? await HTTP.get(final, ua: UA.iphone, referer: Platform.xhs.referer) {
            let html = String(decoding: data, as: UTF8.self)
            if let state = HTML.extractJSON(after: "window.__INITIAL_STATE__", in: html),
               let result = try? Self.xhs(state: state) {
                return result
            }
        }
        if let harvested = try? await Harvester.shared.harvest(url: final, platform: .xhs),
           let result = Self.xhs(harvest: harvested) {
            return result
        }
        throw ParseError.blocked(.xhs)
    }

    static func xhs(state: Any) throws -> ParseResult {
        guard let map = JSONPath.find("noteDetailMap", in: state) as? [String: Any],
              let entry = map.values.first as? [String: Any],
              let note = entry["note"] as? [String: Any] else {
            throw ParseError.notFound("小红书页面里没有笔记数据")
        }
        return try xhs(note: note)
    }

    static func xhs(note: [String: Any]) throws -> ParseResult {
        var title = (note["title"] as? String) ?? ""
        if title.isEmpty { title = (note["desc"] as? String) ?? "" }
        var author = ""
        if let user = note["user"] as? [String: Any] {
            author = (user["nickname"] as? String) ?? (user["nickName"] as? String) ?? ""
        }

        var images: [MediaAsset] = []
        if let list = note["imageList"] as? [[String: Any]] {
            for image in list {
                var raw = image["urlDefault"] as? String
                if raw == nil { raw = image["url"] as? String }
                if raw == nil, let info = image["infoList"] as? [[String: Any]] {
                    raw = info.last?["url"] as? String
                }
                guard let raw, let url = TextUtil.url(raw) else { continue }
                images.append(MediaAsset(url: url, isVideo: false))
            }
        }

        var cover = images.first?.url
        if let video = note["video"] as? [String: Any] {
            if cover == nil, let raw = video["image"] as? String {
                cover = TextUtil.url(raw)
            }
            if let media = video["media"] as? [String: Any],
               let stream = media["stream"] as? [String: Any] {
                for key in ["h264", "h265", "av1"] {
                    guard let list = stream[key] as? [[String: Any]] else { continue }
                    for item in list {
                        guard let raw = item["masterUrl"] as? String, let url = TextUtil.url(raw) else { continue }
                        let alternates = (item["backupUrls"] as? [String] ?? []).compactMap { TextUtil.url($0) }
                        return ParseResult(platform: .xhs, title: title, author: author, cover: cover,
                                           assets: [MediaAsset(url: url, isVideo: true, alternates: alternates)])
                    }
                }
            }
        }

        guard !images.isEmpty else { throw ParseError.notFound("小红书没有给出图片或视频") }
        return ParseResult(platform: .xhs, title: title, author: author, cover: cover, assets: images)
    }

    static func xhs(harvest: Harvested) -> ParseResult? {
        if let raw = harvest.state, let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
           let result = try? xhs(state: json) {
            return result
        }
        let videos = harvest.mediaURLs(platform: .xhs).compactMap { TextUtil.url($0) }
        if let first = videos.first {
            return ParseResult(platform: .xhs, title: harvest.title, author: "",
                               cover: TextUtil.url(harvest.meta["og:image"]),
                               assets: [MediaAsset(url: first, isVideo: true, alternates: Array(videos.dropFirst()))])
        }
        let images = harvest.images.filter { $0.contains("xhscdn") }.compactMap { TextUtil.url($0) }
        guard !images.isEmpty else { return nil }
        return ParseResult(platform: .xhs, title: harvest.title, author: "",
                           cover: images.first,
                           assets: images.map { MediaAsset(url: $0, isVideo: false) })
    }
}
