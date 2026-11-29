import Foundation
import Photos
import UIKit
import ImageIO
import UniformTypeIdentifiers

final class Downloader {
    static let shared = Downloader()

    private var photoAuthorized = false

    func save(_ items: [MediaItem], progress: @escaping (Int, Int) -> Void) async throws -> Int {
        try await authorize()

        var saved = 0
        let total = items.count
        for (offset, item) in items.enumerated() {
            let file = try await download(item)
            defer { try? FileManager.default.removeItem(at: file) }
            try await write(file, kind: item.kind)
            saved += 1
            progress(offset + 1, total)
        }
        return saved
    }

    private func authorize() async throws {
        if photoAuthorized { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ParseError.failed("没有相册权限，去设置里打开")
        }
        photoAuthorized = true
    }

    private func download(_ item: MediaItem) async throws -> URL {
        var request = URLRequest(url: item.url)
        request.setValue(UA.iphone, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.douyin.com/", forHTTPHeaderField: "Referer")
        request.timeoutInterval = 60
        let (temp, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode < 400 else {
            throw ParseError.failed("下载失败：\(item.url.host ?? "")")
        }
        let ext = item.kind == .video ? "mp4" : (item.url.absoluteString.lowercased().contains(".png") ? "png" : "jpg")
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("nm-\(UUID().uuidString).\(ext)")
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: temp, to: target)
        return target
    }

    private func write(_ file: URL, kind: MediaKind) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                if kind == .video {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: file)
                }
            } completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? ParseError.failed("保存到相册失败"))
                }
            }
        }
    }
}
