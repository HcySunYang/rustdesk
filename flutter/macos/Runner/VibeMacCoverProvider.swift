import AVFoundation
import Cocoa
import CryptoKit
import FlutterMacOS
import ImageIO
import UniformTypeIdentifiers

/// Privacy-safe macOS device cover provider (L1).
///
/// Strictly reads the system desktop wallpaper image file via
/// `NSWorkspace.shared.desktopImageURL(for:)` (including static first-frame
/// extraction from HEIC / Dynamic Desktop images via `CGImageSource`).
///
/// Hard privacy & safety invariants:
/// - NEVER captures or screenshots user desktop windows or displays.
/// - NEVER triggers any macOS TCC / system permission prompt.
/// - Silently returns `nil` whenever the wallpaper file is missing, is a
///   directory, is unreadable, or cannot be decoded/compressed within budget,
///   allowing the Flutter layer to fall back cleanly to L3 default glass cover.
final class VibeMacCoverProvider {
    static let shared = VibeMacCoverProvider()

    static let maxWidth: Int = 960
    static let maxHeight: Int = 540
    static let maxJpegBytes: Int = 120 * 1024
    private static let initialJpegQuality: CGFloat = 0.78
    private static let fallbackQualities: [CGFloat] = [0.68, 0.58, 0.48, 0.38, 0.28]
    private static let secondaryMaxWidth: Int = 768
    private static let secondaryMaxHeight: Int = 432
    private static let secondaryQualities: [CGFloat] = [0.68, 0.52, 0.38]

    private struct CachedCover {
        let fingerprint: String
        let coverHash: String
        let jpegData: Data
        let width: Int
        let height: Int
    }

    private let workQueue = DispatchQueue(
        label: "com.viberemote.mac.coverProvider",
        qos: .utility
    )
    private var cachedCover: CachedCover?

    private init() {}

    private static let defaultDesktopFallbackPath =
        "/System/Library/CoreServices/DefaultDesktop.heic"
    private static let maxDirectoryEntriesToScan: Int = 64
    private static let supportedImageExtensions: Set<String> = [
        "heic", "heif", "jpg", "jpeg", "png", "webp", "tif", "tiff", "bmp",
    ]
    private static let supportedVideoExtensions: Set<String> = [
        "mov", "mp4", "m4v",
    ]

    /// Reads the current display's wallpaper file on a background queue and
    /// returns a MethodChannel payload dictionary or `nil` on silent fallback.
    ///
    /// Expected arguments (optional):
    /// - `lastUploadedHash`: `String` — if the computed SHA-256 matches, returns
    ///   `{"unchanged": true, "coverHash": ..., "fingerprint": ...}` without
    ///   re-sending binary bytes across the channel.
    func readDesktopWallpaperCover(
        arguments: [String: Any]?,
        completion: @escaping ([String: Any]?) -> Void
    ) {
        let lastUploadedHash = (arguments?["lastUploadedHash"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let queryCandidateURLs: () -> [URL] = {
            var screens: [NSScreen] = []
            if let main = NSScreen.main {
                screens.append(main)
            }
            for s in NSScreen.screens where !screens.contains(s) {
                screens.append(s)
            }
            var urls: [URL] = []
            var seenPaths = Set<String>()
            for screen in screens {
                if let url = NSWorkspace.shared.desktopImageURL(for: screen),
                   url.isFileURL {
                    let path = url.standardizedFileURL.path
                    if seenPaths.insert(path).inserted {
                        urls.append(url)
                    }
                }
            }
            // Headless Mac mini fallback when NSScreen.screens is empty or
            // yields no file URL.
            let fallbackURL = URL(fileURLWithPath: Self.defaultDesktopFallbackPath)
            if seenPaths.insert(fallbackURL.path).inserted {
                urls.append(fallbackURL)
            }
            return urls
        }

        let dispatchBackground: ([URL]) -> Void = { [weak self] candidateURLs in
            guard let self = self, !candidateURLs.isEmpty else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            self.workQueue.async {
                var payload: [String: Any]?
                for rawURL in candidateURLs {
                    if let resolved = self.processWallpaperURL(
                        rawURL,
                        lastUploadedHash: lastUploadedHash
                    ) {
                        payload = resolved
                        break
                    }
                }
                DispatchQueue.main.async {
                    completion(payload)
                }
            }
        }

        if Thread.isMainThread {
            dispatchBackground(queryCandidateURLs())
        } else {
            DispatchQueue.main.async {
                dispatchBackground(queryCandidateURLs())
            }
        }
    }

    private func processWallpaperURL(
        _ rawURL: URL,
        lastUploadedHash: String?
    ) -> [String: Any]? {
        guard let url = resolveReadableWallpaperFile(from: rawURL) else {
            return nil
        }
        guard let fingerprint = computeFileFingerprint(for: url) else {
            return nil
        }

        if let cached = cachedCover, cached.fingerprint == fingerprint {
            return buildResponse(from: cached, lastUploadedHash: lastUploadedHash)
        }

        guard let decodedImage = decodeStaticFirstFrame(from: url) else {
            return nil
        }

        guard let cropped = centerCrop16By9(decodedImage) else {
            return nil
        }

        let targetWidth = min(cropped.width, Self.maxWidth)
        let targetHeight = min(cropped.height, Self.maxHeight)
        guard targetWidth >= 1, targetHeight >= 1 else {
            return nil
        }

        guard let encoded = encodeWithinBudget(
            cropped,
            width: targetWidth,
            height: targetHeight
        ) else {
            return nil
        }

        let coverHash = sha256Hex(encoded.data)
        let entry = CachedCover(
            fingerprint: fingerprint,
            coverHash: coverHash,
            jpegData: encoded.data,
            width: encoded.width,
            height: encoded.height
        )
        cachedCover = entry
        return buildResponse(from: entry, lastUploadedHash: lastUploadedHash)
    }

    /// Resolves a wallpaper URL to a readable regular file. If the user enabled
    /// macOS "Wallpaper Folder / Shuffle" mode and `desktopImageURL` returns a
    /// directory, deterministically selects the first readable image inside it
    /// (shallow scan bounded to `maxDirectoryEntriesToScan` entries).
    private func resolveReadableWallpaperFile(from rawURL: URL) -> URL? {
        let fm = FileManager.default
        let resolved = rawURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDir) else {
            return nil
        }
        if !isDir.boolValue {
            return fm.isReadableFile(atPath: resolved.path) ? resolved : nil
        }
        guard let entries = try? fm.contentsOfDirectory(
            at: resolved,
            includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        let sorted = entries
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(Self.maxDirectoryEntriesToScan)
        for item in sorted {
            let candidate = item.standardizedFileURL.resolvingSymlinksInPath()
            let ext = candidate.pathExtension.lowercased()
            guard Self.supportedImageExtensions.contains(ext) ||
                  Self.supportedVideoExtensions.contains(ext) else {
                continue
            }
            if fm.isReadableFile(atPath: candidate.path),
               let attrs = try? fm.attributesOfItem(atPath: candidate.path),
               (attrs[.type] as? FileAttributeType) == .typeRegular {
                return candidate
            }
        }
        return nil
    }

    private func buildResponse(
        from entry: CachedCover,
        lastUploadedHash: String?
    ) -> [String: Any] {
        if let lastHash = lastUploadedHash,
           !lastHash.isEmpty,
           lastHash.caseInsensitiveCompare(entry.coverHash) == .orderedSame {
            return [
                "unchanged": true,
                "coverHash": entry.coverHash,
                "contentType": "image/jpeg",
                "width": entry.width,
                "height": entry.height,
                "fingerprint": entry.fingerprint,
            ]
        }

        return [
            "unchanged": false,
            "bytes": FlutterStandardTypedData(bytes: entry.jpegData),
            "coverHash": entry.coverHash,
            "contentType": "image/jpeg",
            "width": entry.width,
            "height": entry.height,
            "fingerprint": entry.fingerprint,
        ]
    }

    /// Computes a stable local file fingerprint `path|mtime_ns|file_size`.
    /// Returns `nil` silently if the path is a directory, missing, or unreadable.
    private func computeFileFingerprint(for url: URL) -> String? {
        let fm = FileManager.default
        let path = url.path
        guard fm.isReadableFile(atPath: path) else {
            return nil
        }
        guard let attrs = try? fm.attributesOfItem(atPath: path) else {
            return nil
        }
        guard let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeRegular else {
            return nil
        }
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0 else {
            return nil
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let mtimeMs = Int64((mtime * 1000.0).rounded())
        return "\(path)|\(mtimeMs)|\(fileSize)"
    }

    /// Decodes frame 0 of a static, dynamic (HEIC), or aerial video (.mov)
    /// wallpaper file without allocating an unbounded 6K/8K bitmap in memory.
    private func decodeStaticFirstFrame(from url: URL) -> CGImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        if let source = CGImageSourceCreateWithURL(
            url as CFURL,
            sourceOptions as CFDictionary
        ), CGImageSourceGetCount(source) > 0 {
            let thumbnailOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 1920,
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                thumbnailOptions as CFDictionary
            ) {
                return thumb
            }
            if let full = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return full
            }
        }

        // Video aerial wallpaper fallback (.mov / .mp4): pure local file read.
        let ext = url.pathExtension.lowercased()
        if Self.supportedVideoExtensions.contains(ext) {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1920, height: 1080)
            if let frame = try? generator.copyCGImage(
                at: CMTime(seconds: 0.5, preferredTimescale: 600),
                actualTime: nil
            ) {
                return frame
            }
            if let frame0 = try? generator.copyCGImage(
                at: .zero,
                actualTime: nil
            ) {
                return frame0
            }
        }

        return nil
    }

    private func centerCrop16By9(_ image: CGImage) -> CGImage? {
        let srcW = image.width
        let srcH = image.height
        guard srcW > 0, srcH > 0 else { return nil }

        let targetAspect = 16.0 / 9.0
        let srcAspect = Double(srcW) / Double(srcH)

        let cropRect: CGRect
        if srcAspect > targetAspect {
            let cropH = srcH
            let cropW = max(1, min(srcW, Int((Double(srcH) * targetAspect).rounded(.down))))
            let cropX = max(0, (srcW - cropW) / 2)
            cropRect = CGRect(x: cropX, y: 0, width: cropW, height: cropH)
        } else {
            let cropW = srcW
            let cropH = max(1, min(srcH, Int((Double(srcW) / targetAspect).rounded(.down))))
            let cropY = max(0, (srcH - cropH) / 2)
            cropRect = CGRect(x: 0, y: cropY, width: cropW, height: cropH)
        }

        if Int(cropRect.width) == srcW && Int(cropRect.height) == srcH {
            return image
        }
        return image.cropping(to: cropRect)
    }

    private func encodeWithinBudget(
        _ cropped: CGImage,
        width: Int,
        height: Int
    ) -> (data: Data, width: Int, height: Int)? {
        if let primaryImage = renderScaled(cropped, width: width, height: height) {
            let qualities = [Self.initialJpegQuality] + Self.fallbackQualities
            for quality in qualities {
                if let jpeg = encodeJPEG(primaryImage, quality: quality),
                   !jpeg.isEmpty,
                   jpeg.count <= Self.maxJpegBytes {
                    return (jpeg, width, height)
                }
            }
        }

        let fallbackW = min(width, Self.secondaryMaxWidth)
        let fallbackH = min(height, Self.secondaryMaxHeight)
        if fallbackW > 0,
           fallbackH > 0,
           (fallbackW < width || fallbackH < height),
           let secondaryImage = renderScaled(cropped, width: fallbackW, height: fallbackH) {
            for quality in Self.secondaryQualities {
                if let jpeg = encodeJPEG(secondaryImage, quality: quality),
                   !jpeg.isEmpty,
                   jpeg.count <= Self.maxJpegBytes {
                    return (jpeg, fallbackW, fallbackH)
                }
            }
        }

        return nil
    }

    private func renderScaled(
        _ image: CGImage,
        width: Int,
        height: Int
    ) -> CGImage? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
            | CGImageAlphaInfo.noneSkipLast.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            return nil
        }
        return mutableData as Data
    }

    private func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
