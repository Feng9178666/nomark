import Foundation

enum Platform: String, CaseIterable {
    case douyin = "抖音"
    case kuaishou = "快手"

    var loginURL: URL? {
        switch self {
        case .douyin: return URL(string: "https://www.douyin.com/")
        case .kuaishou: return URL(string: "https://www.kuaishou.com/")
        }
    }

    static func detect(_ text: String) -> Platform? {
        let lower = text.lowercased()
        if lower.contains("douyin") || lower.contains("iesdou") { return .douyin }
        if lower.contains("kuaishou") || lower.contains("chengzhongtech") || lower.contains("kwai") { return .kuaishou }
        return nil
    }
}

enum MediaKind {
    case video
    case image
}

struct MediaItem: Identifiable {
    let id = UUID()
    let url: URL
    let kind: MediaKind
    /// 实况照片：图片 + 配对视频，保存时合成 Live Photo
    var pairedVideo: URL?
}

struct Work {
    let platform: Platform
    var title: String = ""
    var author: String = ""
    var cover: URL?
    var items: [MediaItem] = []
    var stats: [(label: String, value: String)] = []

    var videoCount: Int { items.filter { $0.kind == .video }.count }
    var imageCount: Int { items.filter { $0.kind == .image }.count }

    var summary: String {
        if videoCount > 0 && imageCount > 0 { return "视频 \(videoCount) · 图片 \(imageCount)" }
        if videoCount > 0 { return "视频 \(videoCount)" }
        return "图片 \(imageCount)"
    }

    var copyText: String {
        var lines: [String] = []
        if !title.isEmpty { lines.append(title) }
        if !author.isEmpty { lines.append("作者：\(author)") }
        if !stats.isEmpty {
            lines.append(stats.map { "\($0.label) \($0.value)" }.joined(separator: " · "))
        }
        return lines.joined(separator: "\n")
    }
}

enum ParseError: LocalizedError {
    case emptyInput
    case unsupported
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .emptyInput: return "先粘贴链接"
        case .unsupported: return "只支持抖音、快手的链接"
        case .failed(let reason): return reason
        }
    }
}
