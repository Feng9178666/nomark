import Foundation
import UIKit
import WebKit

struct Harvested {
    var videoSrc: String?
    var resources: [String] = []
    var images: [String] = []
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
        state = json["state"] as? String
        router = json["router"] as? String
        render = json["render"] as? String
        meta = (json["meta"] as? [String: String]) ?? [:]
        title = (json["title"] as? String) ?? ""
    }

    var isEmpty: Bool {
        (videoSrc ?? "").isEmpty && resources.isEmpty && images.isEmpty && state == nil && router == nil
    }

    /// 页面已经发出去的多媒体请求，按平台挑出可下载的直链
    func mediaURLs(platform: Platform) -> [String] {
        var hits: [String] = []
        if let videoSrc, !videoSrc.isEmpty { hits.append(videoSrc) }
        hits.append(contentsOf: resources)
        let keys: [String]
        switch platform {
        case .douyin:
            keys = ["douyinvod", "aweme.snssdk.com/aweme/v1/play", ".mp4", "v3-", "v26-"]
        case .kuaishou:
            keys = ["kwimgs", "kwaicdn", ".mp4", "gifshow"]
        case .xhs:
            keys = ["sns-video", "xhscdn.com", ".mp4"]
        }
        let filtered = hits.filter { raw in
            guard raw.hasPrefix("http") else { return false }
            let lower = raw.lowercased()
            guard lower.contains(".mp4") || lower.contains("video") || keys.contains(where: { lower.contains($0) }) else {
                return false
            }
            if lower.contains("avatar") || lower.contains("cover") || lower.contains(".jpg") || lower.contains(".png") {
                return false
            }
            return true
        }
        var unique: [String] = []
        for item in filtered where !unique.contains(item) {
            unique.append(item)
        }
        return unique
    }
}

/// 平台页面自带签名逻辑，原生请求拿不到数据时，用官方页面在自己的 WebView 里跑一遍，
/// 再把它渲染出来的数据读回来。全程仍然只访问抖音/快手/小红书的官方域名。
@MainActor
final class Harvester: NSObject, WKNavigationDelegate {
    static let shared = Harvester()

    private var activeWebView: WKWebView?

    func harvest(url: URL, platform: Platform, timeout: TimeInterval = 20) async throws -> Harvested? {
        guard let host = Self.hostWindow() else { return nil }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.navigationDelegate = self
        webView.customUserAgent = UA.iphone
        webView.alpha = 0.02
        webView.isUserInteractionEnabled = false
        webView.scrollView.isScrollEnabled = false
        host.insertSubview(webView, at: 0)
        activeWebView = webView

        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.removeFromSuperview()
            activeWebView = nil
        }

        webView.load(URLRequest(url: url, timeoutInterval: timeout))

        let deadline = Date().addingTimeInterval(timeout)
        var latest: Harvested?

        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 800_000_000)
            let output = try? await webView.evaluateJavaScript(Self.probe)
            guard let raw = output as? String,
                  let data = raw.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                continue
            }
            let harvested = Harvested(json: object)
            if !harvested.isEmpty { latest = harvested }
            if Self.isUseful(harvested, platform: platform) {
                return harvested
            }
        }
        return latest
    }

    private static func isUseful(_ harvested: Harvested, platform: Platform) -> Bool {
        switch platform {
        case .douyin:
            if let router = harvested.router, router.contains("play_addr") { return true }
            if let render = harvested.render, render.contains("play_addr") { return true }
            return !harvested.mediaURLs(platform: .douyin).isEmpty
        case .kuaishou:
            return !harvested.mediaURLs(platform: .kuaishou).isEmpty
        case .xhs:
            if let state = harvested.state,
               state.contains("masterUrl") || state.contains("imageList") || state.contains("noteDetailMap") {
                return true
            }
            return !harvested.mediaURLs(platform: .xhs).isEmpty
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
      out.imgs = images.slice(0, 30);
      try {
        var res = [];
        if (window.performance && performance.getEntriesByType) {
          performance.getEntriesByType("resource").forEach(function (entry) {
            if (entry && entry.name) { res.push(entry.name); }
          });
        }
        out.res = res.slice(0, 200);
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
