import Foundation
import UIKit
import WebKit

struct Harvested {
    var videoSrc: String?
    var resources: [String] = []
    var images: [String] = []
    var bodies: [String] = []
    var state: String?
    var router: String?
    var render: String?
    var meta: [String: String] = [:]
    var title: String = ""

    init() {}

    init(json: [String: Any]) {
        videoSrc = json["video"] as? String
        resources = (json["res"] as? [String]) ?? []
        images = (json["imgs"] as? [String]) ?? []
        bodies = (json["bodies"] as? [String]) ?? []
        state = json["state"] as? String
        router = json["router"] as? String
        render = json["render"] as? String
        meta = (json["meta"] as? [String: String]) ?? [:]
        title = (json["title"] as? String) ?? ""
    }

    var isEmpty: Bool {
        (videoSrc ?? "").isEmpty && resources.isEmpty && images.isEmpty
            && bodies.isEmpty && state == nil && router == nil && render == nil
    }

    var allText: String {
        var parts: [String] = []
        if let router { parts.append(router) }
        if let render { parts.append(render) }
        if let state { parts.append(state) }
        parts.append(contentsOf: bodies)
        return parts.joined(separator: "\n")
    }

    func mediaURLs(platform: Platform) -> [String] {
        var hits: [String] = []
        if let videoSrc, !videoSrc.isEmpty { hits.append(videoSrc) }
        hits.append(contentsOf: resources.filter { $0.lowercased().contains(".mp4") })
        hits.append(contentsOf: Extract.mediaURLs(in: allText))
        var unique: [String] = []
        for item in hits where !unique.contains(item) {
            unique.append(item)
        }
        return unique
    }
}

/// 平台页面自带签名逻辑（抖音 Argus、小红书 x-s），原生请求拿不到数据。
/// 这里在自己的 WebView 里打开官方页面，拦截页面自己发出的接口响应，把它已经拿到的数据读回来。
@MainActor
final class Harvester: NSObject {
    static let shared = Harvester()

    /// 登录态持久化：小红书、抖音网页版登录一次之后可以一直复用
    static let store = WKWebsiteDataStore.default()

    private var keepAlive: [WKWebView] = []

    private static let hook = #"""
    (function () {
      if (window.__nmHook) { return; }
      window.__nmHook = true;
      window.__nmCap = window.__nmCap || [];
      function push(kind, url, body) {
        try {
          var text = String(body || "");
          if (text.length < 40) { return; }
          if (text.length > 900000) { text = text.slice(0, 900000); }
          window.__nmCap.push({ u: String(url || ""), b: text });
          while (window.__nmCap.length > 10) { window.__nmCap.shift(); }
        } catch (e) {}
      }
      try {
        var of = window.fetch;
        if (of) {
          window.fetch = function () {
            var args = arguments;
            var target = "";
            try { target = (args[0] && args[0].url) ? args[0].url : String(args[0] || ""); } catch (e) {}
            var p = of.apply(this, args);
            try {
              p.then(function (r) {
                try { r.clone().text().then(function (t) { push("fetch", target, t); }); } catch (e) {}
              });
            } catch (e) {}
            return p;
          };
        }
      } catch (e) {}
      try {
        var XO = XMLHttpRequest.prototype.open;
        var XS = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (m, u) {
          try { this.__nmU = u; } catch (e) {}
          return XO.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function () {
          var self = this;
          try {
            self.addEventListener("load", function () {
              try {
                var t = self.responseText;
                if (t && t.length > 40) { push("xhr", self.__nmU, t); }
              } catch (e) {}
            });
          } catch (e) {}
          return XS.apply(this, arguments);
        };
      } catch (e) {}
    })();
    """#

    /// 打开一个可见的登录页，让用户在官方页面上登录，cookie 会留在 store 里
    func makeLoginWebView(url: URL) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Self.store
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = UA.iphone
        webView.load(URLRequest(url: url))
        return webView
    }

    func harvest(url: URL, platform: Platform, timeout: TimeInterval = 22) async -> Harvested? {
        let candidates = Self.candidates(for: url, platform: platform)
        var best: Harvested?

        for (target, userAgent) in candidates {
            guard let result = await runOnce(url: target, userAgent: userAgent,
                                             platform: platform, timeout: timeout) else { continue }
            if Self.isUseful(result, platform: platform) { return result }
            if best == nil || result.allText.count > (best?.allText.count ?? 0) {
                best = result
            }
        }
        return best
    }

    private static func candidates(for url: URL, platform: Platform) -> [(URL, String)] {
        switch platform {
        case .douyin:
            var list: [(URL, String)] = []
            if let id = Parser.douyinID(from: url.absoluteString) {
                if let share = URL(string: "https://www.iesdouyin.com/share/video/\(id)/") {
                    list.append((share, UA.iphone))
                }
                if let web = URL(string: "https://www.douyin.com/video/\(id)") {
                    list.append((web, UA.web))
                }
            }
            list.append((url, UA.iphone))
            return list
        case .kuaishou:
            return [(url, UA.iphone)]
        case .xhs:
            return [(url, UA.iphone), (url, UA.web)]
        }
    }

    private func runOnce(url: URL, userAgent: String, platform: Platform, timeout: TimeInterval) async -> Harvested? {
        guard let host = Self.hostWindow() else { return nil }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = Self.store
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addUserScript(
            WKUserScript(source: Self.hook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 860), configuration: config)
        webView.customUserAgent = userAgent
        webView.alpha = 0.02
        webView.isUserInteractionEnabled = false
        webView.scrollView.isScrollEnabled = false
        host.insertSubview(webView, at: 0)
        keepAlive = [webView]

        defer {
            webView.stopLoading()
            webView.removeFromSuperview()
            keepAlive = []
        }

        webView.load(URLRequest(url: url, timeoutInterval: timeout))

        let deadline = Date().addingTimeInterval(timeout)
        var latest: Harvested?
        var ticks = 0

        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 700_000_000)
            ticks += 1
            _ = try? await webView.evaluateJavaScript("document.querySelectorAll('video').forEach(function(v){try{v.muted=true;v.play();}catch(e){}});")
            let output = try? await webView.evaluateJavaScript(Self.probe)
            guard let raw = output as? String,
                  let data = raw.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            let harvested = Harvested(json: object)
            if !harvested.isEmpty { latest = harvested }
            if Self.isUseful(harvested, platform: platform) { return harvested }
            if ticks >= 30 { break }
        }
        return latest
    }

    private static func isUseful(_ harvested: Harvested, platform: Platform) -> Bool {
        switch platform {
        case .douyin:
            if !Extract.mediaURLs(in: harvested.allText).isEmpty { return true }
            return !(harvested.videoSrc ?? "").isEmpty
        case .kuaishou:
            if !harvested.mediaURLs(platform: .kuaishou).isEmpty { return true }
            return !Extract.imageURLs(in: harvested.allText, hosts: ["yximgs", "kwimgs", "kwaicdn"]).isEmpty
        case .xhs:
            if !Extract.mediaURLs(in: harvested.allText).isEmpty { return true }
            if !Extract.imageURLs(in: harvested.allText, hosts: ["xhscdn"]).isEmpty { return true }
            return !(harvested.videoSrc ?? "").isEmpty
        }
    }

    private static func hostWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) { return window }
        }
        return scenes.flatMap { $0.windows }.first
    }

    private static let probe = #"""
    (function () {
      var out = {};
      out.title = document.title || "";
      var video = document.querySelector("video");
      if (video) { out.video = video.currentSrc || video.src || ""; }
      var meta = {};
      document.querySelectorAll("meta").forEach(function (node) {
        var key = node.getAttribute("property") || node.getAttribute("name");
        var content = node.getAttribute("content");
        if (key && content) { meta[key] = content; }
      });
      out.meta = meta;
      var images = [];
      document.querySelectorAll("img").forEach(function (node) {
        var src = node.currentSrc || node.src || "";
        var width = node.naturalWidth || 0;
        if (src.indexOf("http") === 0 && width >= 200) { images.push(src); }
      });
      out.imgs = images.slice(0, 40);
      try {
        var res = [];
        if (window.performance && performance.getEntriesByType) {
          performance.getEntriesByType("resource").forEach(function (entry) {
            if (entry && entry.name) { res.push(entry.name); }
          });
        }
        out.res = res.slice(0, 300);
      } catch (e) {}
      try {
        if (window.__nmCap) {
          out.bodies = window.__nmCap.map(function (item) { return item.b; });
        }
      } catch (e) {}
      try {
        if (window.__INITIAL_STATE__) {
          out.state = JSON.stringify(window.__INITIAL_STATE__).slice(0, 900000);
        }
      } catch (e) {}
      try {
        if (window._ROUTER_DATA) {
          out.router = JSON.stringify(window._ROUTER_DATA).slice(0, 900000);
        }
      } catch (e) {}
      try {
        var render = document.getElementById("RENDER_DATA");
        if (render && render.textContent) {
          out.render = decodeURIComponent(render.textContent).slice(0, 900000);
        }
      } catch (e) {}
      return JSON.stringify(out);
    })()
    """#
}
