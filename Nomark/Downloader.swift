import Foundation
import Photos
import UIKit
import ImageIO
import AVFoundation

final class Downloader {
    static let shared = Downloader()

    private var photoAuthorized = false

    func save(_ items: [MediaItem], progress: @escaping (Int, Int) -> Void) async throws -> Int {
        try await authorize()

        var saved = 0
        let total = items.count
        for (offset, item) in items.enumerated() {
            let file = try await download(item)
            var motionSource: URL?
            if let remote = item.pairedVideo {
                motionSource = try? await download(MediaItem(url: remote, kind: .video))
            }
            defer {
                try? FileManager.default.removeItem(at: file)
                if let motionSource { try? FileManager.default.removeItem(at: motionSource) }
            }

            if let motionSource {
                do {
                    try await writeLivePhoto(image: file, video: motionSource)
                } catch {
                    try await write(file, kind: .image)
                }
            } else {
                try await write(file, kind: item.kind)
            }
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

    // MARK: - 实况照片

    /// 照片侧写 MakerApple 17，视频侧写 quicktime content.identifier，两边必须是同一个值，
    /// 少一边相册就只会存成「一张图 + 一个视频」。
    private func writeLivePhoto(image: URL, video: URL) async throws {
        let assetID = UUID().uuidString
        let jpeg = try makeStillJPEG(image, assetID: assetID)
        let motion = try await makeMotionMOV(video, assetID: assetID)
        defer { try? FileManager.default.removeItem(at: motion) }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let stillOptions = PHAssetResourceCreationOptions()
                stillOptions.originalFilename = "IMG_\(assetID).jpg"
                request.addResource(with: .photo, data: jpeg, options: stillOptions)

                let motionOptions = PHAssetResourceCreationOptions()
                motionOptions.originalFilename = "IMG_\(assetID).mov"
                motionOptions.shouldMoveFile = false
                request.addResource(with: .pairedVideo, fileURL: motion, options: motionOptions)
            } completionHandler: { success, error in
                if success {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: error ?? ParseError.failed("保存实况失败"))
                }
            }
        }
    }

    private func makeStillJPEG(_ source: URL, assetID: String) throws -> Data {
        guard let image = UIImage(contentsOfFile: source.path), let cgImage = image.cgImage else {
            throw ParseError.failed("图片读取失败")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            throw ParseError.failed("图片转换失败")
        }
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.95,
            kCGImagePropertyMakerAppleDictionary: ["17": assetID]
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ParseError.failed("图片转换失败")
        }
        return data as Data
    }

    private func makeMotionMOV(_ source: URL, assetID: String) async throws -> URL {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw ParseError.failed("实况视频轨读取失败")
        }

        let composition = AVMutableComposition()
        if let target = composition.addMutableTrack(withMediaType: .video,
                                                    preferredTrackID: kCMPersistentTrackID_Invalid) {
            try target.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: videoTrack, at: .zero)
            target.preferredTransform = try await videoTrack.load(.preferredTransform)
        }
        if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first,
           let targetAudio = composition.addMutableTrack(withMediaType: .audio,
                                                         preferredTrackID: kCMPersistentTrackID_Invalid) {
            try? targetAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audioTrack, at: .zero)
        }

        guard let exporter = AVAssetExportSession(asset: composition,
                                                  presetName: AVAssetExportPresetPassthrough) else {
            throw ParseError.failed("实况视频导出失败")
        }
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("motion-\(assetID).mov")
        try? FileManager.default.removeItem(at: output)
        exporter.outputURL = output
        exporter.outputFileType = .mov
        exporter.shouldOptimizeForNetworkUse = false

        let identifier = AVMutableMetadataItem()
        identifier.key = "com.apple.quicktime.content.identifier" as NSString
        identifier.keySpace = AVMetadataKeySpace.quickTimeMetadata
        identifier.value = assetID as NSString
        identifier.dataType = "com.apple.metadata.datatype.UTF-8"
        exporter.metadata = [identifier]

        await exporter.export()

        guard exporter.status == .completed, FileManager.default.fileExists(atPath: output.path) else {
            throw exporter.error ?? ParseError.failed("实况视频导出失败")
        }
        return output
    }
}
