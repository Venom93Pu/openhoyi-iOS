import CoreGraphics
import Foundation
import HoyiData
import HoyiPresentation
import HoyiSession
import ImageIO
import UIKit
import UniformTypeIdentifiers
#if canImport(Darwin)
import Darwin
#endif

enum WallpaperNormalizationError: Error, Equatable, Sendable {
    case emptyInput
    case sourceTooLarge
    case unsupportedFormat
    case invalidDimensions
    case decodeFailed
    case encodeFailed
    case symlinkDetected(String)
    case directoryUnavailable(String)
    case ioFailed(String)
}

/// ImageIO-based wallpaper normalizer matching upstream bounds:
/// bakes EXIF orientation into pixels, flattens alpha onto `#DCDCDC`,
/// caps dimensions to `<= 2048px` and `<= 4,000,000` pixels, strips all EXIF/GPS/TIFF metadata,
/// encodes JPEG quality `0.88`, and performs atomic draft-to-final commits with rollback.
enum WallpaperImageNormalizer {
    static let maxSourceBytes = 20 * 1024 * 1024
    static let maxSourceDimension = 32_768
    static let maxSourcePixels: Int64 = 80_000_000
    static let maxDimension = 2048
    static let maxPixels: Int64 = 4_000_000
    static let jpegQuality: Double = 0.88
    private static let matteChannel: CGFloat = 220.0 / 255.0 // #DCDCDC
    private static let maxFullDecodePixels: Int64 = 16_000_000

    private static let allowedSourceUTIs: Set<String> = [
        UTType.jpeg.identifier,
        UTType.png.identifier,
        UTType.webP.identifier,
        UTType.heic.identifier,
        UTType.heif.identifier,
    ]

    /// Normalizes raw image bytes into a metadata-stripped, EXIF-baked JPEG (Q88).
    static func normalizeImageData(_ data: Data) throws -> Data {
        guard !data.isEmpty else { throw WallpaperNormalizationError.emptyInput }
        guard data.count <= maxSourceBytes else { throw WallpaperNormalizationError.sourceTooLarge }

        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false,
        ] as CFDictionary) else {
            throw WallpaperNormalizationError.decodeFailed
        }

        if let typeID = CGImageSourceGetType(source) as String? {
            guard allowedSourceUTIs.contains(typeID) else {
                throw WallpaperNormalizationError.unsupportedFormat
            }
        } else {
            throw WallpaperNormalizationError.unsupportedFormat
        }

        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let rawHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              rawWidth >= 1, rawHeight >= 1,
              rawWidth <= maxSourceDimension, rawHeight <= maxSourceDimension else {
            throw WallpaperNormalizationError.invalidDimensions
        }

        let sourcePixels = Int64(rawWidth) * Int64(rawHeight)
        guard sourcePixels <= maxSourcePixels else {
            throw WallpaperNormalizationError.invalidDimensions
        }

        let orientation = clampedOrientation((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue)
        let swapsAxes = (5...8).contains(orientation)
        let orientedWidth = swapsAxes ? rawHeight : rawWidth
        let orientedHeight = swapsAxes ? rawWidth : rawHeight
        let (targetWidth, targetHeight) = fittedDimensions(width: orientedWidth, height: orientedHeight)

        let decoded: CGImage
        if sourcePixels > maxFullDecodePixels {
            let maxUnorientedTarget = max(swapsAxes ? targetHeight : targetWidth, swapsAxes ? targetWidth : targetHeight)
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: false,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxUnorientedTarget,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
                throw WallpaperNormalizationError.decodeFailed
            }
            decoded = thumb
        } else {
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary) else {
                throw WallpaperNormalizationError.decodeFailed
            }
            decoded = image
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw WallpaperNormalizationError.decodeFailed
        }

        ctx.interpolationQuality = .high
        // Flatten any alpha channel onto a neutral mode-independent #DCDCDC matte.
        ctx.setFillColor(red: matteChannel, green: matteChannel, blue: matteChannel, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

        let w = CGFloat(targetWidth)
        let h = CGFloat(targetHeight)
        let transform = orientationTransform(orientation: orientation, targetWidth: w, targetHeight: h)
        let drawRect = swapsAxes ? CGRect(x: 0, y: 0, width: h, height: w) : CGRect(x: 0, y: 0, width: w, height: h)
        ctx.saveGState()
        ctx.concatenate(transform)
        ctx.draw(decoded, in: drawRect)
        ctx.restoreGState()

        guard let normalizedImage = ctx.makeImage() else {
            throw WallpaperNormalizationError.encodeFailed
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw WallpaperNormalizationError.encodeFailed
        }
        // Pass compression quality only — strips EXIF, GPS, TIFF, IPTC, and orientation tags.
        let destinationProperties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: jpegQuality,
        ]
        CGImageDestinationAddImage(destination, normalizedImage, destinationProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw WallpaperNormalizationError.encodeFailed
        }
        return output as Data
    }

    /// Reads an arbitrary image file safely (rejecting symlinks), normalizes to JPEG Q88,
    /// writes `draft-<uuid>.jpg` atomically, moves to `image-<uuid>.jpg`, commits preference,
    /// rolls back on commit failure, and cleans up older wallpapers best-effort.
    static func importImageData(
        _ data: Data,
        into sandbox: StorageSandbox,
        commitPreference: (String) async throws -> Void
    ) async throws -> String {
        let normalizedJPEG = try normalizeImageData(data)
        try ensureSafeDirectory(sandbox.rootDirectory)
        try ensureSafeDirectory(sandbox.backgroundsDirectory)

        let id = UUID().uuidString.lowercased()
        guard PageBackgroundChoice.isValidPhotoID(id) else {
            throw WallpaperNormalizationError.ioFailed("invalid generated UUID")
        }

        let dir = sandbox.backgroundsDirectory
        let draftURL = dir.appendingPathComponent("draft-\(id).jpg")
        let finalURL = dir.appendingPathComponent("image-\(id).jpg")

        try rejectSymlinkIfPresent(at: draftURL)
        try rejectSymlinkIfPresent(at: finalURL)

        var draftCreated = false
        var finalCreated = false
        do {
            try writeNewDurableFileNoFollow(data: normalizedJPEG, to: draftURL)
            draftCreated = true

            if access(finalURL.path, F_OK) == 0 {
                throw WallpaperNormalizationError.ioFailed("target wallpaper already exists")
            }
            guard rename(draftURL.path, finalURL.path) == 0 else {
                throw WallpaperNormalizationError.ioFailed("atomic move failed: \(errno)")
            }
            draftCreated = false
            finalCreated = true
            guard DurableFileStore.syncDirectory(at: dir) else {
                throw WallpaperNormalizationError.ioFailed("directory sync failed after move")
            }
        } catch {
            if draftCreated {
                _ = DurableFileStore.removeDurable(at: draftURL)
            }
            if finalCreated && !isSymlink(at: finalURL) {
                _ = DurableFileStore.removeDurable(at: finalURL)
            }
            throw error
        }

        do {
            try await commitPreference(id)
        } catch {
            if !isSymlink(at: finalURL) {
                _ = DurableFileStore.removeDurable(at: finalURL)
            }
            throw error
        }

        cleanupStaleFiles(in: dir, keepingFinalName: finalURL.lastPathComponent)
        return id
    }

    /// Reads an image file from disk after verifying it is not a symlink, then runs `importImageData`.
    static func importImageFile(
        at url: URL,
        into sandbox: StorageSandbox,
        commitPreference: (String) async throws -> Void
    ) async throws -> String {
        let raw = try readRegularFileNoFollow(at: url.standardizedFileURL, maxBytes: maxSourceBytes)
        return try await importImageData(raw, into: sandbox, commitPreference: commitPreference)
    }

    /// Loads the persisted wallpaper image strictly by validated lowercase UUID, rejecting symlinks.
    static func loadImage(id: String, in sandbox: StorageSandbox) -> UIImage? {
        guard PageBackgroundChoice.isValidPhotoID(id) else { return nil }
        guard isSafeDirectory(sandbox.rootDirectory), isSafeDirectory(sandbox.backgroundsDirectory) else {
            return nil
        }
        let fileURL = sandbox.backgroundsDirectory.appendingPathComponent("image-\(id).jpg")
        guard let data = try? readRegularFileNoFollow(at: fileURL, maxBytes: maxSourceBytes),
              let source = CGImageSourceCreateWithData(data as CFData, [
                  kCGImageSourceShouldCache: false,
              ] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              (1...maxDimension).contains(w),
              (1...maxDimension).contains(h),
              Int64(w) * Int64(h) <= maxPixels,
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
    }

    // MARK: - Geometry & EXIF Helpers

    private static func clampedOrientation(_ raw: Int?) -> Int {
        guard let raw, (1...8).contains(raw) else { return 1 }
        return raw
    }

    private static func fittedDimensions(width: Int, height: Int) -> (Int, Int) {
        let w = Double(width)
        let h = Double(height)
        let edgeScale = Double(maxDimension) / max(w, h)
        let areaScale = sqrt(Double(maxPixels) / (w * h))
        let scale = min(1.0, min(edgeScale, areaScale))

        var outW = max(1, Int(floor(w * scale)))
        var outH = max(1, Int(floor(h * scale)))
        while outW > maxDimension || outH > maxDimension || Int64(outW) * Int64(outH) > maxPixels {
            if outW >= outH && outW > 1 {
                outW -= 1
            } else if outH > 1 {
                outH -= 1
            } else {
                break
            }
        }
        return (outW, outH)
    }

    /// Maps raw image pixels (drawn bottom-left origin in CGContext) onto `(targetWidth, targetHeight)`.
    private static func orientationTransform(
        orientation: Int,
        targetWidth w: CGFloat,
        targetHeight h: CGFloat
    ) -> CGAffineTransform {
        switch orientation {
        case 2: // upMirrored
            return CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
        case 3: // down (180°)
            return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 4: // downMirrored
            return CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        case 5: // leftMirrored
            return CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: w, ty: h)
        case 6: // right (90° CW)
            return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: h)
        case 7: // rightMirrored
            return CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: // left (90° CCW)
            return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: w, ty: 0)
        default: // up (1)
            return .identity
        }
    }

    // MARK: - Filesystem Safety Helpers

    private static func ensureSafeDirectory(_ url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw WallpaperNormalizationError.symlinkDetected(url.path)
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw WallpaperNormalizationError.directoryUnavailable(url.path)
            }
            return
        }
        guard errno == ENOENT else {
            throw WallpaperNormalizationError.ioFailed("lstat failed for directory: \(errno)")
        }
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(url.path, S_IRWXU)
    }

    private static func isSafeDirectory(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isSymlink(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func rejectSymlinkIfPresent(at url: URL) throws {
        if isSymlink(at: url) {
            throw WallpaperNormalizationError.symlinkDetected(url.path)
        }
    }

    private static func writeNewDurableFileNoFollow(data: Data, to targetURL: URL) throws {
        let fd = open(targetURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw WallpaperNormalizationError.ioFailed("open failed for draft wallpaper: \(errno)")
        }
        var writeOK = true
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let n = write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if n > 0 {
                    offset += n
                } else if n == -1 && errno == EINTR {
                    continue
                } else {
                    writeOK = false
                    break
                }
            }
        }
        let synced = writeOK && DurableFileStore.syncDescriptor(fd)
        let closed = close(fd) == 0
        guard writeOK && synced && closed else {
            unlink(targetURL.path)
            throw WallpaperNormalizationError.ioFailed("failed writing draft wallpaper")
        }
    }

    private static func readRegularFileNoFollow(at url: URL, maxBytes: Int) throws -> Data {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw WallpaperNormalizationError.ioFailed("file unavailable: \(errno)")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw WallpaperNormalizationError.symlinkDetected(url.path)
        }
        guard fileType == S_IFREG else {
            throw WallpaperNormalizationError.ioFailed("expected regular file")
        }
        guard st.st_size > 0, st.st_size <= Int64(maxBytes) else {
            throw st.st_size == 0
                ? WallpaperNormalizationError.emptyInput
                : WallpaperNormalizationError.sourceTooLarge
        }

        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ELOOP { throw WallpaperNormalizationError.symlinkDetected(url.path) }
            throw WallpaperNormalizationError.ioFailed("open failed: \(errno)")
        }
        defer { _ = close(fd) }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = chunk.withUnsafeMutableBytes { buf in
                read(fd, buf.baseAddress, buf.count)
            }
            if count > 0 {
                guard data.count + count <= maxBytes else {
                    throw WallpaperNormalizationError.sourceTooLarge
                }
                data.append(contentsOf: chunk[..<count])
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw WallpaperNormalizationError.ioFailed("read failed: \(errno)")
            }
        }
        return data
    }

    private static func cleanupStaleFiles(in directory: URL, keepingFinalName: String) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        for name in names where name != keepingFinalName {
            let isManagedFinal = name.hasPrefix("image-") && name.hasSuffix(".jpg")
            let isManagedDraft = name.hasPrefix("draft-") && name.hasSuffix(".jpg")
            guard isManagedFinal || isManagedDraft else { continue }
            let url = directory.appendingPathComponent(name)
            guard !isSymlink(at: url) else { continue }
            _ = DurableFileStore.removeDurable(at: url)
        }
    }
}
