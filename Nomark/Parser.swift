import Foundation

final class Parser {
    static let shared = Parser()

    func parse(_ raw: String) async throws -> Work {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ParseError.emptyInput }
        guard let url = TextUtil.firstURL(in: text) else { throw ParseError.emptyInput }

        let platform: Platform
        if let detected = Platform.detect(url.absoluteString) {
            platform = detected
        } else if let detected = Platform.detect(text) {
            platform = detected
        } else {
            throw ParseError.unsupported
        }

        switch platform {
        case .douyin: return try await douyin(url)
        case .kuaishou: return try await kuaishou(url)
        case .xhs: return try await xhs(url)
        }
    }

    // MARK: - 抖音

    private func douyin(_ url: URL) async throws -> Work {
        var current = url
        var html = ""
        var meta: [String: String] = [:]

        if let (data, final) = try? await HTTP.get(url, ua: UA.iphone) {
            current = final
            html = String(decoding: data, as: UTF8.self)
            meta = metaTags(in: html)
        }

        if let work = buildDouyin(from: html, meta: meta), !work.items.isEmpty {
            return work
        }

        let awemeID = Parser.douyinID(from: current.absoluteString) ?? Parser.douyinID(from: url.absoluteString)
        if let awemeID {
            for page in ["https://www.iesdouyin.com/share/video/\(awemeID)/",
                         "https://www.iesdouyin.com/share/note/\(awemeID)/"] {
                guard let pageURL = URL(string: page),
                      let (data, _) = try? await HTTP.get(pageURL, ua: UA.iphone) else { continue }
                let pageHTML = String(decoding: data, as: UTF8.self)
                if let work = buildDouyin(from: pageHTML, meta: metaTags(in: pageHTML)), !work.items.isEmpty {
                    return work
                }
            }
        }

        if let harvested = await Harvester.shared.harvest(url: current, platform: .douyin),
           let work = buildDouyin(from: harvested.allText, meta: harvested.meta,
                                  videoSrc: harvested.videoSrc, title: harvested.title),
           !work.items.isEmpty {
            return work
        }
        throw ParseError.failed("抖音没有拿到视频地址，可能是作品已删除或需要先在应用里登录抖音")
    }

    private func buildDouyin(from text: String, meta: [String: String], videoSrc: String? = nil, title: String = "") -> Work? {
        guard !text.isEmpty || videoSrc != nil else { return nil }
        var work = Work(platform: .douyin)

        let heading = Extract.jsonString("desc", in: text)
        work.title = heading ?? (meta["og:title"] ?? title)
        work.author = Extract.jsonString("nickname", in: text) ?? ""

        var urls = Extract.mediaURLs(in: text)
        if let videoSrc, !videoSrc.isEmpty, !urls.contains(videoSrc) {
            urls.insert(videoSrc, at: 0)
        }

        var items: [MediaItem] = []
        if let first = urls.first, let url = TextUtil.url(first) {
            items.append(MediaItem(url: url, kind: .video))
        } else if let uri = Extract.douyinVideoID(in: text), let url = Extract.douyinPlayURL(uri: uri) {
            items.append(MediaItem(url: url, kind: .video))
        }

        if items.isEmpty {
            let images = Extract.imageURLs(in: text, hosts: ["douyinpic", "byteimg", "pstatp"])
            for raw in images.prefix(30) {
                if let url = TextUtil.url(raw) {
                    items.append(MediaItem(url: url, kind: .image))
                }
            }
        }

        work.items = items
        if let cover = meta["og:image"].flatMap(TextUtil.url) {
            work.cover = cover
        } else if let cover = items.first(where: { $0.kind == .video })?.url {
            work.cover = nil
        } else {
            work.cover = items.first?.url
        }
        work.stats = stats(in: text, keys: [("点赞", "digg_count"), ("评论", "comment_count"),
                                            ("收藏", "collect_count"), ("分享", "share_count")])
        return work
    }

    // MARK: - 快手

    private func kuaishou(_ url: URL) async throws -> Work {
        var html = ""
        var final = url
        if let (data, resolved) = try? await HTTP.get(url, ua: UA.iphone) {
            html = String(decoding: data, as: UTF8.self)
            final = resolved
        }
        if let work = buildKuaishou(from: html), !work.items.isEmpty {
            return work
        }
        if let harvested = await Harvester.shared.harvest(url: final, platform: .kuaishou),
           let work = buildKuaishou(from: harvested.allText, videoSrc: harvested.videoSrc,
                                    meta: harvested.meta, images: harvested.images),
           !work.items.isEmpty {
            return work
        }
        throw ParseError.failed("快手没有拿到内容，链接可能失效")
    }

    private func buildKuaishou(from text: String, videoSrc: String? = nil,
                               meta: [String: String] = [:], images: [String] = []) -> Work? {
        guard !text.isEmpty || videoSrc != nil || !images.isEmpty else { return nil }
        var work = Work(platform: .kuaishou)
        work.title = Extract.jsonString("caption", in: text)
            ?? Extract.jsonString("shareCaption", in: text)
            ?? meta["og:title"] ?? ""
        work.author = Extract.jsonString("userName", in: text)
            ?? Extract.jsonString("user_name", in: text) ?? ""

        var items: [MediaItem] = []
        var urls = Extract.mediaURLs(in: text)
        if let videoSrc, !videoSrc.isEmpty, !urls.contains(videoSrc) {
            urls.insert(videoSrc, at: 0)
        }
        if let first = urls.first, let url = TextUtil.url(first) {
            items.append(MediaItem(url: url, kind: .video))
        }

        // 图集：ext_params.atlas.cdn[0] + atlas.list[]，另外把页面里的图床直链也收进来
        if let json = HTML.extractJSON(after: "window.INIT_STATE", in: text),
           let atlas = JSONPath.find("atlas", in: json) as? [String: Any] {
            let host = (atlas["cdn"] as? [String])?.first
            if let list = atlas["list"] as? [String], let host {
                for path in list {
                    let raw = path.hasPrefix("http") ? path : "https://\(host)/\(path)"
                    if let url = TextUtil.url(raw) {
                        items.append(MediaItem(url: url, kind: .image))
                    }
                }
            }
        }

        if items.isEmpty {
            var gallery = Extract.imageURLs(in: text, hosts: ["yximgs", "kwimgs", "kwaicdn"])
            for raw in images where !gallery.contains(raw) { gallery.append(raw) }
            for raw in gallery.prefix(30) {
                if let url = TextUtil.url(raw) {
                    if items.contains(where: { $0.url == url }) { continue }
                    items.append(MediaItem(url: url, kind: .image))
                }
            }
        }

        work.items = items
        if let raw = Extract.jsonString("coverUrl", in: text), let url = TextUtil.url(raw) {
            work.cover = url
        } else {
            work.cover = items.first?.url
        }
        work.stats = stats(in: text, keys: [("点赞", "likeCount"), ("评论", "commentCount"),
                                            ("浏览", "viewCount"), ("收藏", "collectCount")])
        return work
    }

    // MARK: - 小红书

    private func xhs(_ url: URL) async throws -> Work {
        var final = url
        if let (data, resolved) = try? await HTTP.get(url, ua: UA.iphone) {
            final = resolved
            let html = String(decoding: data, as: UTF8.self)
            if let note = noteJSON(from: html), let work = buildXHS(text: note, meta: metaTags(in: html)),
               !work.items.isEmpty {
                return work
            }
        }

        if let noteID = XHSWeb.noteID(from: final) ?? XHSWeb.noteID(from: url),
           let note = await XHSWeb.fetch(noteID: noteID, token: XHSWeb.token(from: final) ?? XHSWeb.token(from: url)) {
            var work = Work(platform: .xhs)
            work.title = note.title
            work.author = note.author
            if let video = note.video, let videoURL = TextUtil.url(video) {
                work.items.append(MediaItem(url: videoURL, kind: .video))
            }
            for raw in note.images {
                if let imageURL = TextUtil.url(raw), !work.items.contains(where: { $0.url == imageURL }) {
                    work.items.append(MediaItem(url: imageURL, kind: .image))
                }
            }
            work.cover = work.items.first?.url
            if note.liked > 0 { work.stats.append(("点赞", Parser.format(note.liked))) }
            if note.collected > 0 { work.stats.append(("收藏", Parser.format(note.collected))) }
            if note.comment > 0 { work.stats.append(("评论", Parser.format(note.comment))) }
            if !work.items.isEmpty { return work }
        }

        if let harvested = await Harvester.shared.harvest(url: final, platform: .xhs),
           let work = buildXHS(text: harvested.allText, meta: harvested.meta,
                               videoSrc: harvested.videoSrc, extra: harvested.images),
           !work.items.isEmpty {
            return work
        }
        throw ParseError.failed("小红书没有拿到内容。先在「在应用内登录小红书」登录一次，再解析分享链接（分享链接里要带 xsec_token）。")
    }

    private func noteJSON(from html: String) -> String? {
        guard let json = HTML.extractJSON(after: "window.__INITIAL_STATE__", in: html),
              let map = JSONPath.find("noteDetailMap", in: json) as? [String: Any],
              let entry = map.values.first as? [String: Any],
              let note = entry["note"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: note, options: []) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func buildXHS(text: String, meta: [String: String], videoSrc: String? = nil, extra: [String] = []) -> Work? {
        guard !text.isEmpty || videoSrc != nil || !extra.isEmpty else { return nil }
        var work = Work(platform: .xhs)
        work.title = Extract.jsonString("title", in: text)
            ?? Extract.jsonString("desc", in: text)
            ?? meta["og:title"] ?? ""
        work.author = Extract.jsonString("nickname", in: text) ?? ""

        var items: [MediaItem] = []
        if let master = Extract.jsonString("masterUrl", in: text) ?? Extract.jsonString("master_url", in: text),
           let url = TextUtil.url(master) {
            items.append(MediaItem(url: url, kind: .video))
        } else if let first = Extract.mediaURLs(in: text).first, let url = TextUtil.url(first) {
            items.append(MediaItem(url: url, kind: .video))
        } else if let videoSrc, let url = TextUtil.url(videoSrc) {
            items.append(MediaItem(url: url, kind: .video))
        }

        if items.isEmpty {
            var gallery: [String] = []
            for key in ["urlDefault", "url_default", "urlPre", "url"] {
                guard let regex = try? NSRegularExpression(pattern: "\"\\(key)\"\\s*:\\s*\"(https[^\"]+)\"") else { continue }
                let ns = text as NSString
                for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    let raw = Extract.unescape(ns.substring(with: match.range(at: 1)))
                    if (raw.contains("xhscdn") || raw.contains("sns-webpic")), !gallery.contains(raw) {
                        gallery.append(raw)
                    }
                }
            }
            for raw in extra where raw.contains("xhscdn") && !gallery.contains(raw) {
                gallery.append(raw)
            }
            let filtered = gallery.filter {
                $0.contains(".jpg") || $0.contains(".webp") || $0.contains(".png") || $0.contains("sns-webpic")
            }
            for raw in filtered.prefix(40) {
                if let url = TextUtil.url(raw) {
                    items.append(MediaItem(url: url, kind: .image))
                }
            }
        }

        work.items = items
        work.cover = meta["og:image"].flatMap(TextUtil.url) ?? items.first?.url
        work.stats = stats(in: text, keys: [("点赞", "likedCount"), ("收藏", "collectedCount"),
                                            ("评论", "commentCount")])
        return work
    }

    // MARK: - 通用

    private func metaTags(in html: String) -> [String: String] {
        var meta: [String: String] = [:]
        let pattern = "<meta[^>]+(?:property|name)=\"([^\"]+)\"[^>]+content=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return meta }
        let ns = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: match.range(at: 1))
            let value = ns.substring(with: match.range(at: 2))
            meta[key] = value
        }
        return meta
    }

    private func stats(in text: String, keys: [(String, String)]) -> [(label: String, value: String)] {
        var result: [(String, String)] = []
        for (label, key) in keys {
            guard let value = Extract.jsonInt(key, in: text), value > 0 else { continue }
            result.append((label, Self.format(value)))
        }
        return result
    }

    static func format(_ value: Int) -> String {
        if value >= 100_000_000 {
            return String(format: "%.1f亿", Double(value) / 100_000_000)
        }
        if value >= 10_000 {
            return String(format: "%.1f万", Double(value) / 10_000)
        }
        return "\(value)"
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
}
