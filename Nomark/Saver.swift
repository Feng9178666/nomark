import Foundation
import Photos
import UIKit

enum Saver {
    static func save(_ assets: [MediaAsset], platform: Platform) async throws -> Int {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SaveError.permission
        }

        var saved = 0
        var lastError: Error?

        for asset in assets {
            do {
                let file = try await download(asset, platform: platform)
                defer { try? FileManager.default.removeItem(at: file) }

                if asset.isVideo {
                    try await perform {
                        _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file)
                    }
                } else {
                    let data = try Data(contentsOf: file)
                    guard let image = UIImage(data: data) else { throw SaveError.badMedia }
                    try await perform {
                        _ = PHAssetChangeRequest.creationRequestForAsset(from: image)
                    }
                }
                saved += 1
            } catch {
                lastError = error
            }
        }

        if saved == 0 { throw lastError ?? SaveError.badMedia }
        return saved
    }

    private static func perform(_ changes: @escaping () -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges(changes) { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? SaveError.badMedia)
                }
            }
        }
    }

    private static func download(_ asset: MediaAsset, platform: Platform) async throws -> URL {
        var lastError: Error?
        for url in [asset.url] + asset.alternates {
            do {
                return try await fetch(url, platform: platform)
            } catch {
                lastError = error
            }
        }
        throw lastError ?? SaveError.download
    }

    private static func fetch(_ url: URL, platform: Platform) async throws -> URL {
        var request = URLRequest(url: url)
        request.setValue(UA.iphone, forHTTPHeaderField: "User-Agent")
        request.setValue(platform.referer, forHTTPHeaderField: "Referer")
        request.setValue("*/*", forHTTPHeaderField: "Accept")

        let (temp, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw SaveError.download
        }

        let mime = (response.mimeType ?? "").lowercased()
        var ext = "mp4"
        if mime.contains("jpeg") {
            ext = "jpg"
        } else if mime.contains("png") {
            ext = "png"
        } else if mime.contains("webp") {
            ext = "webp"
        } else if mime.contains("quicktime") {
            ext = "mov"
        } else if mime.hasPrefix("video/") {
            ext = "mp4"
        } else if mime.hasPrefix("image/") {
            ext = "jpg"
        } else {
            let path = url.path.lowercased()
            if path.hasSuffix(".jpg") || path.hasSuffix(".jpeg") {
                ext = "jpg"
            } else if path.hasSuffix(".png") {
                ext = "png"
            } else if path.hasSuffix(".webp") {
                ext = "webp"
            }
        }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomark-\(UUID().uuidString).\(ext)")
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temp, to: destination)

        let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard size > 1024 else { throw SaveError.download }
        return destination
    }
}
