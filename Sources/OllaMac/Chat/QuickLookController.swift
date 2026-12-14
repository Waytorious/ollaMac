import AppKit
import AVFoundation
import Quartz

@MainActor
final class QuickLookPreviewManager: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookPreviewManager()

    private var previewURLs: [URL] = []

    func present(urls: [URL], initialIndex: Int = 0) {
        let validURLs = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !validURLs.isEmpty else { return }

        self.previewURLs = validURLs
        let clampedIndex = max(0, min(initialIndex, validURLs.count - 1))

        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.reloadData()
            panel.currentPreviewItemIndex = clampedIndex
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.dataSource = self
            panel.delegate = self
            panel.currentPreviewItemIndex = clampedIndex
            panel.makeKeyAndOrderFront(nil)
        }
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated {
            previewURLs.count
        }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated {
            guard index >= 0 && index < previewURLs.count else { return nil }
            return previewURLs[index] as NSURL
        }
    }
}

final class AttachmentMediaHelper: @unchecked Sendable {
    static let shared = AttachmentMediaHelper()
    private let videoThumbnailCache = NSCache<NSString, NSImage>()
    private let imageThumbnailCache = NSCache<NSString, NSImage>()

    func cachedImageThumbnail(for path: String, maxPixelSize: Int = 1200) -> NSImage? {
        imageThumbnailCache.object(forKey: "\(path)#\(maxPixelSize)" as NSString)
    }

    @MainActor
    func loadImageThumbnail(path: String, maxPixelSize: Int = 1200) async -> NSImage? {
        let cacheKey = "\(path)#\(maxPixelSize)" as NSString
        if let cached = imageThumbnailCache.object(forKey: cacheKey) {
            return cached
        }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)

        let cgImage: CGImage? = await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let pixelW = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let pixelH = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let maxSourceDim = max(pixelW, pixelH)
            let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1

            // For normal-sized chat images with standard orientation, decode original crisp pixels directly.
            if orientation == 1 && maxSourceDim > 0 && maxSourceDim <= maxPixelSize {
                if let direct = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
                    return direct
                }
            }

            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        }.value

        guard let cgImage else { return nil }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        imageThumbnailCache.setObject(nsImage, forKey: cacheKey)
        return nsImage
    }

    func fileIcon(for filename: String, path: String) -> NSImage {
        if FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        let ext = (filename as NSString).pathExtension
        if !ext.isEmpty {
            return NSWorkspace.shared.icon(forFileType: ext)
        }
        return NSWorkspace.shared.icon(forFileType: "public.data")
    }

    func cachedVideoThumbnail(for path: String) -> NSImage? {
        videoThumbnailCache.object(forKey: path as NSString)
    }

    @MainActor
    func loadVideoThumbnail(path: String) async -> NSImage? {
        if let cached = videoThumbnailCache.object(forKey: path as NSString) {
            return cached
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return nil }

        let cgImage: CGImage? = await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 480, height: 320)
            return try? generator.copyCGImage(at: CMTime(seconds: 0.2, preferredTimescale: 600), actualTime: nil)
        }.value

        guard let cgImage else { return nil }
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        videoThumbnailCache.setObject(nsImage, forKey: path as NSString)
        return nsImage
    }

    static func formattedDuration(ms: Int64) -> String? {
        guard ms > 0 else { return nil }
        let totalSec = max(1, Int((Double(ms) / 1000.0).rounded()))
        let mins = totalSec / 60
        let secs = totalSec % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
