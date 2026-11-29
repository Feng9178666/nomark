import Foundation
import UIKit
import WebKit

/// 小红书：原生请求会被它的网关返回 406，改成在页面里用页面自己的签名函数调它自己的接口。
enum XHSWeb {
    struct Note {
        var title: String = ""
        var author: String = ""
        var images: [String] = []
        var video: String?
        var liked: Int = 0
        var collected: Int = 0
        var comment: Int = 0

        var isEmpty: Bool { images.isEmpty && video == nil }
    }

    static func noteID(from url: URL) -> String? {
        let text = url.absoluteString
        for pattern in ["/explore/([0-9a-f]{16,32})", "/discovery/item/([0-9a-f]{16,32})", "/item/([0-9a-f]{16,32})"] {
            if let hit = TextUtil.firstGroup(pattern, in: text) { return hit }
        }
        return nil
    }

    static func token(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        return components.queryItems?.first(where: { $0.name == "xsec_token" })?.value
    }

    @MainActor
    static func fetch(noteID: String, token: String?, timeout: TimeInterval = 28) async -> Note? {
        guard let host = Self.hostWindow() else { return nil }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = Harvester.store
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: config)
        webView.customUserAgent = UA.web
        webView.alpha = 0.02
        webView.isUserInteractionEnabled = false
        host.insertSubview(webView, at: 0)

        defer {
            webView.stopLoading()
            webView.removeFromSuperview()
        }

        if let page = URL(string: "https://www.xiaohongshu.com/explore/\(noteID)") {
            webView.load(URLRequest(url: page))
        }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_500_000_000)

            // 页面脚本已就绪，用它自己的签名函数调 feed 接口
            if let result = try? await webView.callAsyncJavaScript(Self.script,
                                                                  arguments: ["noteID": noteID,
                                                                              "token": token ?? ""],
                                                                  in: nil,
                                                                  contentWorld: .page),
               let raw = result as? String,
               let data = raw.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let note = parse(object), !note.isEmpty {
                return note
            }

            // 页面自身已经渲染出的笔记也读一次
            if let result = try? await webView.evaluateJavaScript(
                "window.__INITIAL_STATE__ ? JSON.stringify(window.__INITIAL_STATE__) : ''"),
               let raw = result as? String,
               let data = raw.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let map = JSONPath.find("noteDetailMap", in: object) as? [String: Any],
               let entry = map.values.first as? [String: Any],
               let card = entry["note"] as? [String: Any],
               let note = parseNoteCard(card), !note.isEmpty {
                return note
            }
        }
        return nil
    }

    private static let script = """
    const path = "/api/sns/web/v1/feed";
    const body = {
      source_note_id: noteID,
      image_formats: ["jpg", "webp", "avif"],
      extra: { need_body_topic: "1" },
      xsec_source: "pc_feed"
    };
    if (token && token.length > 0) { body.xsec_token = token; }
    const headers = { "Content-Type": "application/json;charset=UTF-8" };
    try {
      if (typeof window._webmsxyw === "function") {
        const sign = window._webmsxyw(path, body);
        if (sign) {
          headers["X-t"] = String(sign["X-t"]);
          headers["X-S"] = sign["X-s"];
          headers["X-S-Common"] = sign["X-s-common"];
        }
      }
    } catch (e) {}
    const response = await fetch(path, {
      method: "POST",
      headers: headers,
      body: JSON.stringify(body),
      credentials: "include"
    });
    return await response.text();
    """

    private static func parse(_ object: [String: Any]) -> Note? {
        var items: Any?
        if let data = object["data"] as? [String: Any] {
            items = data["items"]
        }
        if items == nil { items = object["items"] }
        guard let list = items as? [[String: Any]], let first = list.first,
              let card = first["note_card"] as? [String: Any] else { return nil }
        return parseNoteCard(card)
    }

    private static func parseNoteCard(_ card: [String: Any]) -> Note? {
        var note = Note()
        note.title = (card["title"] as? String) ?? (card["desc"] as? String) ?? ""
        if let user = card["user"] as? [String: Any] {
            note.author = (user["nickname"] as? String) ?? (user["nick_name"] as? String) ?? ""
        }
        if let interact = card["interact_info"] as? [String: Any] {
            note.liked = number(interact["liked_count"])
            note.collected = number(interact["collected_count"])
            note.comment = number(interact["comment_count"])
        }
        if let images = card["image_list"] as? [[String: Any]] {
            for image in images {
                if let raw = (image["url_default"] as? String) ?? (image["urlDefault"] as? String),
                   let url = TextUtil.url(raw) {
                    note.images.append(url.absoluteString)
                } else if let info = image["info_list"] as? [[String: Any]],
                          let raw = info.last?["url"] as? String,
                          let url = TextUtil.url(raw) {
                    note.images.append(url.absoluteString)
                }
            }
        }
        if let video = card["video"] as? [String: Any],
           let media = video["media"] as? [String: Any],
           let stream = media["stream"] as? [String: Any] {
            for key in ["h264", "h265", "av1"] {
                guard let list = stream[key] as? [[String: Any]] else { continue }
                if let raw = (list.first?["master_url"] as? String) ?? (list.first?["masterUrl"] as? String),
                   let url = TextUtil.url(raw) {
                    note.video = url.absoluteString
                    break
                }
            }
        }
        if note.isEmpty && note.title.isEmpty && note.author.isEmpty { return nil }
        return note
    }

    private static func number(_ value: Any?) -> Int {
        if let int = value as? Int { return int }
        if let text = value as? String { return Int(text) ?? 0 }
        return 0
    }

    private static func hostWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) { return window }
        }
        return scenes.flatMap { $0.windows }.first
    }
}
