import Foundation

enum Platform: String {
    case douyin = "抖音"
    case kuaishou = "快手"
    case xhs = "小红书"

    var symbol: String {
        switch self {
        case .douyin: return "music.note.tv"
        case .kuaishou: return "bolt.horizontal.circle"
        case .xhs: return "book.closed"
        }
    }

    var referer: String {
        switch self {
        case .douyin: return "https://www.douyin.com/"
        case .kuaishou: return "https://v.kuaishou.com/"
        case .xhs: return "https://www.xiaohongshu.com/"
        }
    }
}

struct MediaAsset: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    let isVideo: Bool
    var alternates: [URL] = []
}

struct ParseResult {
    let platform: Platform
    let title: String
    let author: String
    let cover: URL?
    let assets: [MediaAsset]

    var hasVideo: Bool { assets.contains { $0.isVideo } }
}

enum ParseError: LocalizedError {
    case invalidLink
    case unsupported
    case notFound(String)
    case network(String)
    case blocked(Platform)

    var errorDescription: String? {
        switch self {
        case .invalidLink:
            return "没有识别到链接，粘贴整段分享文字也可以"
        case .unsupported:
            return "只支持抖音、快手、小红书的链接"
        case .notFound(let text):
            return text.isEmpty ? "没有解析到内容" : text
        case .network(let text):
            return text
        case .blocked(let platform):
            return "\(platform.rawValue)页面没有返回内容，请在 App 里登录一次\(platform.rawValue)后重试"
        }
    }
}

enum SaveError: LocalizedError {
    case permission
    case download
    case badMedia

    var errorDescription: String? {
        switch self {
        case .permission: return "没有相册写入权限，去设置里打开"
        case .download: return "文件下载失败，换一条链接试试"
        case .badMedia: return "拿到的文件不是可用的视频或图片"
        }
    }
}
