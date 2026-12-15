import UIKit
import ImageIO

/// Videos and route photos on disk (Documents/videos and Documents/route_photos).
///
/// Route photos are saved upright (the EXIF rotation is applied to the pixels) and at most
/// [photoMaxSide] px, so marker positions (fractions of the image) always line up.
enum MediaFiles {

    static let photoMaxSide: CGFloat = 2048

    private static var fm: FileManager { .default }

    static var documents: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var videosDir: URL { directory("videos") }
    static var photosDir: URL { directory("route_photos") }
    static var holdCropsDir: URL { directory("hold_crops") }

    private static func directory(_ name: String) -> URL {
        let url = documents.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func timestamp() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    // MARK: Videos

    static func videoURL(_ fileName: String?) -> URL? {
        guard let fileName else { return nil }
        let url = videosDir.appendingPathComponent(fileName)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    /// Copies a picked or recorded video into app storage (picker/camera files are temporary),
    /// in 4 MB chunks so [progress] (0…1) can be shown for long clips. Returns the new file name.
    static func storeVideo(from source: URL, progress: (Double) -> Void = { _ in }) -> String? {
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
        let name = "attempt_\(timestamp()).\(ext)"
        let destination = videosDir.appendingPathComponent(name)
        let total = (try? fm.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? 0
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            guard fm.createFile(atPath: destination.path, contents: nil) else { return nil }
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var copied: Int64 = 0
            var lastReported = -1
            while let chunk = try input.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
                copied += Int64(chunk.count)
                if total > 0 {
                    let pct = Int(copied * 100 / total)
                    if pct != lastReported {
                        lastReported = pct
                        progress(Double(min(pct, 100)) / 100)
                    }
                }
            }
            progress(1)
            return name
        } catch {
            try? fm.removeItem(at: destination)
            return nil
        }
    }

    /// Bytes used by saved videos, route photos, and hold close-ups (shown in About).
    static func storageUsedBytes() -> Int64 {
        [videosDir, photosDir, holdCropsDir].reduce(0) { sum, dir in
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return sum + files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
    }

    static func deleteVideo(_ fileName: String?) {
        guard let fileName else { return }
        try? fm.removeItem(at: videosDir.appendingPathComponent(fileName))
    }

    // MARK: Route photos

    static func photoURL(_ fileName: String?) -> URL? {
        guard let fileName else { return nil }
        let url = photosDir.appendingPathComponent(fileName)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    /// Saves an upright JPEG copy of [image], scaled to at most [photoMaxSide] px. Returns the file name.
    static func storePhoto(_ image: UIImage) -> String? {
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        guard pixelW > 0, pixelH > 0 else { return nil }
        let scale = min(1, photoMaxSide / max(pixelW, pixelH))
        let target = CGSize(width: floor(pixelW * scale), height: floor(pixelH * scale))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        // draw(in:) applies the image orientation, so the result is upright pixels
        let upright = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let data = upright.jpegData(compressionQuality: 0.9) else { return nil }
        let name = "route_\(timestamp()).jpg"
        do {
            try data.write(to: photosDir.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    static func deletePhoto(_ fileName: String?) {
        guard let fileName else { return }
        try? fm.removeItem(at: photosDir.appendingPathComponent(fileName))
    }

    // MARK: Hold close-up crops

    static func holdCropURL(_ fileName: String?) -> URL? {
        guard let fileName else { return nil }
        let url = holdCropsDir.appendingPathComponent(fileName)
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    /// Saves a cropped close-up JPEG of a single hold into Documents/hold_crops/.
    static func storeHoldCrop(_ image: UIImage) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.88) else { return nil }
        let name = "hold_\(timestamp())_\(UUID().uuidString.prefix(6)).jpg"
        do {
            try data.write(to: holdCropsDir.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    static func loadHoldCrop(_ fileName: String?) -> UIImage? {
        guard let url = holdCropURL(fileName) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    static func deleteHoldCrop(_ fileName: String?) {
        guard let fileName else { return }
        try? fm.removeItem(at: holdCropsDir.appendingPathComponent(fileName))
    }

    private static let photoCache = NSCache<NSString, UIImage>()

    /// Photo decoded to roughly [maxPixel] px on its long side, with a small memory cache.
    static func loadPhoto(_ fileName: String?, maxPixel: CGFloat) async -> UIImage? {
        guard let fileName, let url = photoURL(fileName) else { return nil }
        let key = "\(fileName):\(Int(maxPixel))" as NSString
        if let cached = photoCache.object(forKey: key) { return cached }
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
        if let image { photoCache.setObject(image, forKey: key) }
        return image
    }
}
