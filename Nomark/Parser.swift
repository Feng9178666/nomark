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
        throw ParseError.failed("抖音没有拿到内容，可能是作品已删除；也可以先「在应用内登录抖音」再解析")
    }

    private func buildDouyin(from text: String, meta: [String: String],
                             videoSrc: String? = nil, title: String = "") -> Work? {
        guard !text.isEmpty || videoSrc != nil else { return nil }
        var work = Work(platform: .douyin)

        work.title = Extract.jsonString("desc", in: text) ?? (meta["og:title"] ?? title)
        work.author = Extract.jsonString("nickname", in: text) ?? ""

        var items: [MediaItem] = []

        // 视频作品
        var urls = Extract.mediaURLs(in: text)
        if let videoSrc, !videoSrc.isEmpty, !urls.contains(videoSrc) {
            urls.insert(videoSrc, at: 0)
        }
        if let first = urls.first, let url = TextUtil.url(first) {
            items.append(MediaItem(url: url, kind: .video))
        } else if let uri = Extract.douyinVideoID(in: text), let url = Extract.douyinPlayURL(uri: uri) {
            items.append(MediaItem(url: url, kind: .video))
        }

        // 图文 / 实况：按 images[] 结构化取，同一张图只留一张
        let livePhotos = Extract.douyinImages(in: text)
        if !livePhotos.isEmpty {
            var seen = Set<String>()
            for entry in livePhotos {
                let key = Extract.imageKey(entry.image)
                if seen.contains(key) { continue }
                seen.insert(key)
                guard let imageURL = TextUtil.url(entry.image) else { continue }
                let paired = entry.video.flatMap(TextUtil.url)
                if items.contains(where: { $0.url == imageURL }) { continue }
                items.append(MediaItem(url: imageURL, kind: .image, pairedVideo: paired))
            }
        }

        // 兜底：页面里散落的图片直链，依旧按图片指纹去重
        if items.filter({ $0.kind == .image }).isEmpty {
            let gallery = Extract.uniqueImages(Extract.imageURLs(in: text, hosts: ["douyinpic", "byteimg", "pstatp"]))
            let videoKeys = items.filter { $0.kind == .video }.map { Extract.imageKey($0.url.absoluteString) }
            for raw in gallery.prefix(40) {
                let key = Extract.imageKey(raw)
                if videoKeys.contains(key) { continue }
                guard let url = TextUtil.url(raw) else { continue }
                if items.contains(where: { $0.url == url }) { continue }
                items.append(MediaItem(url: url, kind: .image))
            }
        }

        work.items = items
        work.cover = meta["og:image"].flatMap(TextUtil.url) ?? items.first?.url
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

        if items.isEmpty {
            var gallery: [String] = []
            if let json = HTML.extractJSON(after: "window.INIT_STATE", in: text),
               let atlas = JSONPath.find("atlas", in: json) as? [String: Any],
               let host = (atlas["cdn"] as? [String])?.first,
               let list = atlas["list"] as? [String] {
                for path in list {
                    gallery.append(path.hasPrefix("http") ? path : "https://\(host)/\(path)")
                }
            }
            let scattered = Extract.imageURLs(in: text, hosts: ["yximgs", "kwimgs", "kwaicdn"])
            gallery.append(contentsOf: images)
            for raw in Extract.uniqueImages(gallery + scattered) {
                guard let url = TextUtil.url(raw) else { continue }
                if items.contains(where: { $0.url == url }) { continue }
                items.append(MediaItem(url: url, kind: .image))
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

    // MARK: - 通用

    private func metaTags(in html: String) -> [String: String] {
        var meta: [String: String] = [:]
        let pattern = "<meta[^>]+(?:property|name)=\"([^\"]+)\"[^>]+content=\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return meta }
        let ns = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            meta[ns.substring(with: match.range(at: 1))] = ns.substring(with: match.range(at: 2))
        }
        return meta
    }

    private func stats(in text: String, keys: [(String, String)]) -> [(label: String, value: String)] {
        var result: [(String, String)] = []
        for (label, key) in keys {
            guard let value = Extract.jsonInt(key, in: text), value > 0 else { continue }
            result.append((label, Parser.format(value)))
        }
        return result
    }

    static func format(_ value: Int) -> String {
        if value >= 100_000_000 { return String(format: "%.1f亿", Double(value) / 100_000_000) }
        if value >= 10_000 { return String(format: "%.1f万", Double(value) / 10_000) }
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
