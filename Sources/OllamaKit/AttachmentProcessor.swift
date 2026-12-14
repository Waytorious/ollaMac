import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public enum AttachmentError: Error, LocalizedError, Equatable {
    case fileNotFound(String)
    case unsupportedFileType(String)
    case fileTooLarge(String, sizeDescription: String, limitDescription: String)
    case unreadableFile(String)
    case binaryFileNotSupported(String)
    case processingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let name):
            return "File not found: \(name)."
        case .unsupportedFileType(let name):
            return "Unsupported file type: \(name)."
        case .fileTooLarge(let name, let sizeDesc, let limitDesc):
            return "\(name) is too large (\(sizeDesc)). Maximum allowed size is \(limitDesc)."
        case .unreadableFile(let name):
            return "Could not read file: \(name)."
        case .binaryFileNotSupported(let name):
            return "\(name) appears to be a binary file and cannot be read as text."
        case .processingFailed(let message):
            return message
        }
    }
}

public final class AttachmentProcessor: Sendable {
    public let storageDirectory: URL
    public let maxImageDimension: Int
    public let maxVideoFrames: Int
    public let maxVideoDimension: Int
    public let maxExtractedCharacters: Int
    public let maxImageBytes: Int64
    public let maxVideoBytes: Int64
    public let maxDocumentBytes: Int64

    public init(
        storageDirectory: URL = AttachmentProcessor.defaultStorageDirectory(),
        maxImageDimension: Int = 1536,
        maxVideoFrames: Int = 6,
        maxVideoDimension: Int = 1024,
        maxExtractedCharacters: Int = 64_000,
        maxImageBytes: Int64 = 50 * 1024 * 1024,
        maxVideoBytes: Int64 = 300 * 1024 * 1024,
        maxDocumentBytes: Int64 = 25 * 1024 * 1024
    ) {
        self.storageDirectory = storageDirectory
        self.maxImageDimension = maxImageDimension
        self.maxVideoFrames = maxVideoFrames
        self.maxVideoDimension = maxVideoDimension
        self.maxExtractedCharacters = maxExtractedCharacters
        self.maxImageBytes = maxImageBytes
        self.maxVideoBytes = maxVideoBytes
        self.maxDocumentBytes = maxDocumentBytes
    }

    public static func defaultStorageDirectory(appName: String = "OllaMac") -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent(appName, isDirectory: true)
            .appendingPathComponent("Attachments", isDirectory: true)
    }

    // MARK: - File Classification & Dynamic Picker Filtering

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "webp", "tif", "tiff", "gif", "bmp"
    ]

    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm"
    ]

    private static let documentExtensions: Set<String> = [
        "pdf", "txt", "md", "markdown", "rtf", "rtfd", "docx", "doc",
        "json", "jsonl", "yaml", "yml", "xml", "csv", "tsv", "html", "htm", "css", "scss",
        "swift", "c", "h", "cpp", "hpp", "cc", "cxx", "m", "mm",
        "py", "js", "ts", "tsx", "jsx", "rs", "go", "java", "kt", "kts",
        "rb", "php", "sh", "zsh", "bash", "fish", "sql", "toml", "ini", "conf", "env", "log"
    ]

    private static let knownExtensionlessNames: Set<String> = [
        "makefile", "dockerfile", "podfile", "gemfile", "rakefile", "procfile", "readme", "license"
    ]

    public static func classify(url: URL) -> AttachmentKind? {
        let ext = url.pathExtension.lowercased()
        let basename = url.lastPathComponent.lowercased()

        if imageExtensions.contains(ext) {
            return .image
        }
        if videoExtensions.contains(ext) {
            return .video
        }
        if documentExtensions.contains(ext) || (ext.isEmpty && knownExtensionlessNames.contains(basename)) {
            return .document
        }

        if let utType = UTType(filenameExtension: ext) {
            if utType.conforms(to: .image) {
                return .image
            }
            if utType.conforms(to: .movie) {
                return .video
            }
            if utType.conforms(to: .pdf) ||
               utType.conforms(to: .text) ||
               utType.conforms(to: .sourceCode) ||
               utType.conforms(to: .json) ||
               utType.conforms(to: .xml) ||
               utType.conforms(to: .rtf) ||
               utType.conforms(to: .rtfd) {
                return .document
            }
        }

        return nil
    }

    public static func allowedContentTypes(
        for capabilities: ModelCapabilityRecord,
        categoryFilter: AttachmentKind? = nil
    ) -> [UTType] {
        guard !capabilities.isEmbeddingOnly else {
            return []
        }

        var types: [UTType] = []

        let includeImages = (categoryFilter == nil || categoryFilter == .image) && capabilities.supportsVision
        let includeVideos = (categoryFilter == nil || categoryFilter == .video) && capabilities.supportsVision
        let includeDocs = (categoryFilter == nil || categoryFilter == .document)

        if includeImages {
            types.append(contentsOf: [.png, .jpeg, .heic, .tiff, .gif, .bmp])
            if let webp = UTType("org.webmproject.webp") {
                types.append(webp)
            }
        }

        if includeVideos {
            types.append(contentsOf: [.mpeg4Movie, .quickTimeMovie, .movie])
            if let m4v = UTType(filenameExtension: "m4v") {
                types.append(m4v)
            }
        }

        if includeDocs {
            types.append(contentsOf: [
                .pdf, .plainText, .utf8PlainText, .sourceCode,
                .json, .xml, .commaSeparatedText, .rtf, .rtfd, .html
            ])
            for ext in ["md", "yaml", "yml", "docx", "swift", "py", "ts", "js", "c", "cpp", "h", "rs", "go", "log"] {
                if let t = UTType(filenameExtension: ext) {
                    types.append(t)
                }
            }
        }

        return types
    }

    // MARK: - Processing Pipeline

    public func process(url: URL) async throws -> PreparedAttachment {
        let storageDir = self.storageDirectory
        let maxImgDim = self.maxImageDimension
        let maxVidFrames = self.maxVideoFrames
        let maxVidDim = self.maxVideoDimension
        let maxChars = self.maxExtractedCharacters
        let maxImgBytes = self.maxImageBytes
        let maxVidBytes = self.maxVideoBytes
        let maxDocBytes = self.maxDocumentBytes

        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            guard fm.fileExists(atPath: url.path) else {
                throw AttachmentError.fileNotFound(url.lastPathComponent)
            }
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                throw AttachmentError.unsupportedFileType(url.lastPathComponent)
            }
            guard let kind = AttachmentProcessor.classify(url: url) else {
                throw AttachmentError.unsupportedFileType(url.lastPathComponent)
            }

            let sourceAttrs = try? fm.attributesOfItem(atPath: url.path)
            let sourceSize = (sourceAttrs?[.size] as? NSNumber)?.int64Value ?? 0
            let limitBytes: Int64
            switch kind {
            case .image: limitBytes = maxImgBytes
            case .video: limitBytes = maxVidBytes
            case .document: limitBytes = maxDocBytes
            }
            if sourceSize > limitBytes {
                let actualDesc = ByteCountFormatter.string(fromByteCount: sourceSize, countStyle: .file)
                let limitDesc = ByteCountFormatter.string(fromByteCount: limitBytes, countStyle: .file)
                throw AttachmentError.fileTooLarge(url.lastPathComponent, sizeDescription: actualDesc, limitDescription: limitDesc)
            }

            try fm.createDirectory(at: storageDir, withIntermediateDirectories: true)

            let id = UUID().uuidString
            let safeName = AttachmentProcessor.sanitizeFilename(url.lastPathComponent)
            let destURL = storageDir.appendingPathComponent("\(id)_\(safeName)", isDirectory: false)
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: url, to: destURL)

            let attrs = try fm.attributesOfItem(atPath: destURL.path)
            let byteSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mimeType = AttachmentProcessor.mimeType(for: destURL, kind: kind)

            switch kind {
            case .image:
                let encoded = try AttachmentProcessor.encodeImageFile(
                    at: destURL,
                    maxDimension: maxImgDim
                )
                return PreparedAttachment(
                    id: id,
                    kind: .image,
                    filename: url.lastPathComponent,
                    mimeType: mimeType,
                    storageURL: destURL,
                    byteSize: byteSize,
                    width: encoded.width,
                    height: encoded.height,
                    durationMs: 0,
                    extractedText: "",
                    base64Frames: [encoded.base64]
                )

            case .video:
                let videoResult = try AttachmentProcessor.extractVideoKeyframes(
                    at: destURL,
                    maxFrames: maxVidFrames,
                    maxDimension: maxVidDim
                )
                return PreparedAttachment(
                    id: id,
                    kind: .video,
                    filename: url.lastPathComponent,
                    mimeType: mimeType,
                    storageURL: destURL,
                    byteSize: byteSize,
                    width: videoResult.width,
                    height: videoResult.height,
                    durationMs: videoResult.durationMs,
                    extractedText: videoResult.summary,
                    base64Frames: videoResult.base64Frames
                )

            case .document:
                let text = try AttachmentProcessor.extractDocumentText(
                    at: destURL,
                    originalFilename: url.lastPathComponent,
                    maxCharacters: maxChars
                )
                return PreparedAttachment(
                    id: id,
                    kind: .document,
                    filename: url.lastPathComponent,
                    mimeType: mimeType,
                    storageURL: destURL,
                    byteSize: byteSize,
                    width: 0,
                    height: 0,
                    durationMs: 0,
                    extractedText: text,
                    base64Frames: []
                )
            }
        }.value
    }

    public func processImageData(_ data: Data, filename: String = "Clipboard.png") async throws -> PreparedAttachment {
        let storageDir = self.storageDirectory
        let maxImgDim = self.maxImageDimension
        let maxImgBytes = self.maxImageBytes

        if Int64(data.count) > maxImgBytes {
            let actualDesc = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
            let limitDesc = ByteCountFormatter.string(fromByteCount: maxImgBytes, countStyle: .file)
            throw AttachmentError.fileTooLarge(filename, sizeDescription: actualDesc, limitDescription: limitDesc)
        }

        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try fm.createDirectory(at: storageDir, withIntermediateDirectories: true)

            let id = UUID().uuidString
            let safeName = AttachmentProcessor.sanitizeFilename(filename)
            let destURL = storageDir.appendingPathComponent("\(id)_\(safeName)", isDirectory: false)
            try data.write(to: destURL, options: .atomic)

            let encoded = try AttachmentProcessor.encodeImageFile(at: destURL, maxDimension: maxImgDim)
            let mimeType = AttachmentProcessor.mimeType(for: destURL, kind: .image)

            return PreparedAttachment(
                id: id,
                kind: .image,
                filename: filename,
                mimeType: mimeType,
                storageURL: destURL,
                byteSize: Int64(data.count),
                width: encoded.width,
                height: encoded.height,
                durationMs: 0,
                extractedText: "",
                base64Frames: [encoded.base64]
            )
        }.value
    }

    public func reloadBase64Frames(for record: AttachmentRecord) async -> [String] {
        let url = URL(fileURLWithPath: record.storagePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }

        let maxImgDim = self.maxImageDimension
        let maxVidFrames = self.maxVideoFrames
        let maxVidDim = self.maxVideoDimension

        return await Task.detached(priority: .utility) {
            switch record.kind {
            case AttachmentKind.image.rawValue:
                return (try? AttachmentProcessor.encodeImageFile(at: url, maxDimension: maxImgDim).base64)
                    .map { [$0] } ?? []
            case AttachmentKind.video.rawValue:
                return (try? AttachmentProcessor.extractVideoKeyframes(
                    at: url,
                    maxFrames: maxVidFrames,
                    maxDimension: maxVidDim
                ).base64Frames) ?? []
            default:
                return []
            }
        }.value
    }

    public static func composePromptPayload(
        userText: String,
        attachments: [PreparedAttachment]
    ) -> (content: String, images: [String]) {
        var contextSections: [String] = []
        var images: [String] = []

        for attachment in attachments {
            switch attachment.kind {
            case .image:
                images.append(contentsOf: attachment.base64Frames)
            case .video:
                images.append(contentsOf: attachment.base64Frames)
                if !attachment.extractedText.isEmpty {
                    contextSections.append("[Video Attachment: \(attachment.filename)]\n\(attachment.extractedText)")
                }
            case .document:
                if !attachment.extractedText.isEmpty {
                    contextSections.append("[Attached File: \(attachment.filename)]\n\(attachment.extractedText)")
                } else {
                    contextSections.append("[Attached File: \(attachment.filename) (empty)]")
                }
            }
        }

        let trimmedUser = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        if contextSections.isEmpty {
            return (trimmedUser, images)
        }
        let joinedContext = contextSections.joined(separator: "\n\n")
        if trimmedUser.isEmpty {
            return (joinedContext, images)
        }
        return ("\(trimmedUser)\n\n\(joinedContext)", images)
    }

    // MARK: - Internal Media Helpers

    private struct EncodedImageResult {
        let base64: String
        let width: Int
        let height: Int
    }

    private struct VideoExtractionResult {
        let base64Frames: [String]
        let width: Int
        let height: Int
        let durationMs: Int64
        let summary: String
    }

    private static func encodeImageFile(at url: URL, maxDimension: Int) throws -> EncodedImageResult {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw AttachmentError.unreadableFile(url.lastPathComponent)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AttachmentError.processingFailed("Could not decode image \(url.lastPathComponent).")
        }

        let encodedData = try encodeCGImage(cgImage)
        return EncodedImageResult(
            base64: FastBase64.encode(encodedData),
            width: cgImage.width,
            height: cgImage.height
        )
    }

    private static func encodeCGImage(_ image: CGImage, quality: CGFloat = 0.85) throws -> Data {
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            hasAlpha = true
        default:
            hasAlpha = false
        }

        let targetType = hasAlpha ? UTType.png.identifier : UTType.jpeg.identifier
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, targetType as CFString, 1, nil) else {
            throw AttachmentError.processingFailed("Failed to create image encoder.")
        }
        let props: [CFString: Any] = hasAlpha ? [:] : [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw AttachmentError.processingFailed("Failed to encode image.")
        }
        return mutableData as Data
    }

    private static func extractVideoKeyframes(
        at url: URL,
        maxFrames: Int,
        maxDimension: Int
    ) throws -> VideoExtractionResult {
        let asset = AVURLAsset(url: url)
        let duration = asset.duration
        let durationSeconds = CMTimeGetSeconds(duration)
        guard durationSeconds.isFinite && durationSeconds > 0 else {
            throw AttachmentError.processingFailed("Video has no readable duration: \(url.lastPathComponent).")
        }

        let videoTracks = asset.tracks(withMediaType: .video)
        guard let track = videoTracks.first else {
            throw AttachmentError.processingFailed("No video track found in \(url.lastPathComponent).")
        }

        let transformedSize = track.naturalSize.applying(track.preferredTransform)
        let naturalWidth = Int(abs(transformedSize.width).rounded())
        let naturalHeight = Int(abs(transformedSize.height).rounded())

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxDimension, height: maxDimension)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        let frameCount: Int
        if durationSeconds < 1.0 {
            frameCount = 2
        } else if durationSeconds < 3.0 {
            frameCount = min(maxFrames, 4)
        } else {
            frameCount = max(2, maxFrames)
        }

        var frames: [String] = []
        frames.reserveCapacity(frameCount)

        for index in 0..<frameCount {
            let fraction = frameCount == 1 ? 0.5 : (Double(index) + 0.5) / Double(frameCount)
            let timestamp = CMTime(seconds: durationSeconds * fraction, preferredTimescale: 600)
            if let cgImage = try? generator.copyCGImage(at: timestamp, actualTime: nil),
               let encoded = try? encodeCGImage(cgImage, quality: 0.80) {
                frames.append(FastBase64.encode(encoded))
            }
        }

        guard !frames.isEmpty else {
            throw AttachmentError.processingFailed("Could not extract keyframes from \(url.lastPathComponent).")
        }

        let durationMs = Int64((durationSeconds * 1000.0).rounded())
        let summary = String(
            format: "Duration: %.1fs, Resolution: %dx%d, Keyframes attached: %d",
            durationSeconds,
            naturalWidth,
            naturalHeight,
            frames.count
        )

        return VideoExtractionResult(
            base64Frames: frames,
            width: naturalWidth,
            height: naturalHeight,
            durationMs: durationMs,
            summary: summary
        )
    }

    private static func extractDocumentText(
        at url: URL,
        originalFilename: String,
        maxCharacters: Int
    ) throws -> String {
        let ext = url.pathExtension.lowercased()
        let rawText: String

        if ext == "pdf" {
            guard let pdf = PDFDocument(url: url) else {
                throw AttachmentError.unreadableFile(originalFilename)
            }
            var pages: [String] = []
            pages.reserveCapacity(pdf.pageCount)
            for idx in 0..<pdf.pageCount {
                if let pageText = pdf.page(at: idx)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !pageText.isEmpty {
                    pages.append(pageText)
                }
            }
            rawText = pages.joined(separator: "\n\n")
        } else if ext == "rtf" || ext == "rtfd" || ext == "docx" || ext == "doc" {
            let attr = try NSAttributedString(url: url, options: [:], documentAttributes: nil)
            rawText = attr.string
        } else {
            let data = try Data(contentsOf: url)
            let sample = data.prefix(8192)
            if sample.contains(0) {
                throw AttachmentError.binaryFileNotSupported(originalFilename)
            }
            if let utf8 = String(data: data, encoding: .utf8) {
                rawText = utf8
            } else if let latin1 = String(data: data, encoding: .isoLatin1) {
                rawText = latin1
            } else {
                throw AttachmentError.unreadableFile(originalFilename)
            }
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= maxCharacters {
            return trimmed
        }

        let prefix = trimmed.prefix(maxCharacters)
        return "\(prefix)\n\n[Truncated at \(maxCharacters) characters]"
    }

    private static func mimeType(for url: URL, kind: AttachmentKind) -> String {
        if let utType = UTType(filenameExtension: url.pathExtension.lowercased()),
           let mime = utType.preferredMIMEType {
            return mime
        }
        switch kind {
        case .image: return "image/jpeg"
        case .video: return "video/mp4"
        case .document: return "text/plain"
        }
    }

    private static func sanitizeFilename(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let parts = name.components(separatedBy: invalid).filter { !$0.isEmpty }
        let joined = parts.joined(separator: "_")
        return joined.isEmpty ? "attachment" : joined
    }
}
