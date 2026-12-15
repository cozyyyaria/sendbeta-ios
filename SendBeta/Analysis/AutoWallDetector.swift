import UIKit
import AVFoundation

struct WallDetectionResult: Sendable {
    enum Source: String, Sendable {
        case coreML = "On-Device Core ML"
        case remoteAPI = "Cloud Scanner"
        case onDeviceColorContrast = "On-Device Auto-Detect"
    }

    let holds: [ScannedHold]
    let clusters: [CandidateCluster]
    let quality: CaptureQualityReport
    let source: Source
    let primaryClusterId: String?

    /// Holds marked active for the primary detected route cluster (or all holds if only 1 cluster).
    var activeHolds: [ScannedHold] {
        holds.filter(\.inActiveRoute)
    }
}

/// Unified wall-hold auto-detector used by Route photos, Capture (Photo & Video), and WallScannerView.
/// Runs automatically in priority order:
///  1. Bundled Core ML YOLO model (`OnDeviceHoldDetector`),
///  2. Configured `/api/scan-wall` endpoint,
///  3. Built-in offline CIELAB wall-contrast hold blob detector + chalk/wall-filtered color clustering.
enum AutoWallDetector {

    /// Detects holds on a wall photo, clusters them by color (ignoring chalk & wall background),
    /// and marks the strongest candidate cluster as active.
    static func detect(
        in image: UIImage,
        cmPerNormUnit: Double? = nil,
        remoteEndpoint: String? = UserDefaults.standard.string(forKey: "scanWallEndpoint")
    ) async -> WallDetectionResult {
        let quality = WallImageQualityChecker.analyze(image)

        // 1. Try bundled Core ML YOLO model first
        if let mlHolds = OnDeviceHoldDetector.detectHolds(in: image), !mlHolds.isEmpty {
            return finalize(rawHolds: mlHolds, image: image, quality: quality, cmPerNormUnit: cmPerNormUnit, source: .coreML)
        }

        // 2. Try configured remote `/api/scan-wall` backend
        if let endpoint = remoteEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
           !endpoint.isEmpty,
           let url = URL(string: endpoint),
           let apiHolds = await detectViaAPI(image: image, url: url),
           !apiHolds.isEmpty {
            return finalize(rawHolds: apiHolds, image: image, quality: quality, cmPerNormUnit: cmPerNormUnit, source: .remoteAPI)
        }

        // 3. Built-in offline CIELAB wall-contrast hold blob detector (always available out of the box)
        let localHolds = await Task.detached(priority: .userInitiated) {
            detectHoldBlobsLocally(in: image)
        }.value

        return finalize(
            rawHolds: localHolds,
            image: image,
            quality: quality,
            cmPerNormUnit: cmPerNormUnit,
            source: .onDeviceColorContrast
        )
    }

    /// Extracts an upright preview frame from a climbing video and auto-detects wall holds on it.
    static func detectFromVideoFirstFrame(url: URL) async -> (image: UIImage, result: WallDetectionResult)? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        guard let cg = try? await gen.image(at: .zero).image else { return nil }
        let image = UIImage(cgImage: cg)
        let result = await detect(in: image)
        return (image, result)
    }

    private static func finalize(
        rawHolds: [ScannedHold],
        image: UIImage,
        quality: CaptureQualityReport,
        cmPerNormUnit: Double?,
        source: WallDetectionResult.Source
    ) -> WallDetectionResult {
        let (colored, clusters) = HoldColorClusterer.cluster(
            holds: rawHolds,
            in: image,
            cmPerNormUnit: cmPerNormUnit
        )
        var marked = colored
        let primary = clusters.first
        if let primary, clusters.count > 1 {
            for idx in marked.indices {
                marked[idx].inActiveRoute = primary.holdIds.contains(marked[idx].id)
            }
        }
        return WallDetectionResult(
            holds: marked,
            clusters: clusters,
            quality: quality,
            source: source,
            primaryClusterId: primary?.id
        )
    }

    private static func detectViaAPI(image: UIImage, url: URL) async -> [ScannedHold]? {
        guard let jpeg = image.jpegData(compressionQuality: 0.82) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "imageBase64": jpeg.base64EncodedString(),
            "mimeType": "image/jpeg",
            "wallAngle": "Vertical"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawHolds = json["holds"] as? [[String: Any]] else {
            return nil
        }
        return rawHolds.enumerated().map { idx, h in
            ScannedHold(
                id: (h["id"] as? String) ?? "api-\(idx)",
                x: (h["x"] as? Double) ?? 0.5,
                y: (h["y"] as? Double) ?? 0.5,
                w: (h["w"] as? Double) ?? 0.06,
                h: (h["h"] as? Double) ?? 0.06,
                colorName: (h["colorName"] as? String) ?? "Hold",
                colorHex: 0xD9FF52,
                holdType: (h["holdType"] as? String) ?? "Jug",
                confidence: (h["confidence"] as? Double) ?? 0.9,
                isStartCandidate: (h["isStartCandidate"] as? Bool) ?? false,
                inActiveRoute: true
            )
        }
    }

    /// Fast, offline climbing-hold detector using CIELAB wall-background subtraction + 4-connected components.
    /// Finds distinct colorful or high-contrast hold blobs on a climbing wall while rejecting specular glare,
    /// white chalk smudges, tiny speckles, and giant background regions.
    static func detectHoldBlobsLocally(in image: UIImage) -> [ScannedHold] {
        guard let cg = image.cgImage else { return [] }
        let targetW = 200
        let targetH = max(120, Int((Double(cg.height) / Double(max(cg.width, 1))) * Double(targetW)))
        let bytesPerRow = targetW * 4
        var rgba = [UInt8](repeating: 0, count: targetH * bytesPerRow)

        guard let ctx = CGContext(
            data: &rgba,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        let pixelCount = targetW * targetH
        var labs = [HoldColorClusterer.LAB](repeating: .init(l: 50, a: 0, b: 0), count: pixelCount)
        var sats = [Double](repeating: 0, count: pixelCount)
        var vals = [Double](repeating: 0, count: pixelCount)

        // 1. Convert downscaled image to CIELAB and sample neutral pixels to estimate wall background color
        var wallLs: [Double] = []
        var wallAs: [Double] = []
        var wallBs: [Double] = []
        wallLs.reserveCapacity(pixelCount / 4)
        wallAs.reserveCapacity(pixelCount / 4)
        wallBs.reserveCapacity(pixelCount / 4)

        for y in 0..<targetH {
            for x in 0..<targetW {
                let idx = y * targetW + x
                let off = y * bytesPerRow + x * 4
                let r = Double(rgba[off]) / 255.0
                let g = Double(rgba[off + 1]) / 255.0
                let b = Double(rgba[off + 2]) / 255.0
                let maxC = max(r, g, b), minC = min(r, g, b)
                let sat = maxC > 0 ? (maxC - minC) / maxC : 0
                let lab = HoldColorClusterer.rgbToLab(r: r, g: g, b: b)
                labs[idx] = lab
                sats[idx] = sat
                vals[idx] = maxC

                // Neutral low-saturation pixels represent the wall panels
                if sat < 0.22 && maxC > 0.12 && maxC < 0.92 && (x % 2 == 0) && (y % 2 == 0) {
                    wallLs.append(lab.l)
                    wallAs.append(lab.a)
                    wallBs.append(lab.b)
                }
            }
        }

        let wallBg: HoldColorClusterer.LAB
        if !wallLs.isEmpty {
            wallLs.sort(); wallAs.sort(); wallBs.sort()
            let mid = wallLs.count / 2
            wallBg = HoldColorClusterer.LAB(l: wallLs[mid], a: wallAs[mid], b: wallBs[mid])
        } else {
            wallBg = HoldColorClusterer.LAB(l: 60, a: 0, b: 0)
        }

        // 2. Build foreground hold mask: strong CIELAB contrast from wall OR colorful hold pixels; ignore white chalk/glare
        var mask = [Bool](repeating: false, count: pixelCount)
        for i in 0..<pixelCount {
            let maxC = vals[i], sat = sats[i]
            // Reject white chalk & spotlight glare
            if maxC > 0.84 && sat < 0.18 { continue }
            let dE = HoldColorClusterer.deltaE(labs[i], wallBg)
            let isColorfulHold = sat >= 0.28 && dE >= 18.0
            let isHighContrastDarkOrBrightHold = dE >= 34.0 && maxC < 0.86
            if isColorfulHold || isHighContrastDarkOrBrightHold {
                mask[i] = true
            }
        }

        // 3. 4-connected component extraction
        var visited = [Bool](repeating: false, count: pixelCount)
        var queue = [Int]()
        queue.reserveCapacity(256)

        struct RawBlob {
            let minX: Int, maxX: Int, minY: Int, maxY: Int
            let area: Int
            let avgDeltaE: Double
            let avgSat: Double
        }
        var blobs: [RawBlob] = []

        let minArea = max(14, pixelCount / 1600)
        let maxArea = pixelCount / 18

        for y in 1..<(targetH - 1) {
            for x in 1..<(targetW - 1) {
                let start = y * targetW + x
                guard mask[start], !visited[start] else { continue }

                visited[start] = true
                queue.removeAll(keepingCapacity: true)
                queue.append(start)
                var head = 0

                var minX = x, maxX = x, minY = y, maxY = y
                var area = 0
                var dESum = 0.0
                var satSum = 0.0

                while head < queue.count {
                    let cur = queue[head]
                    head += 1
                    let cy = cur / targetW
                    let cx = cur - cy * targetW

                    area += 1
                    dESum += HoldColorClusterer.deltaE(labs[cur], wallBg)
                    satSum += sats[cur]
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }

                    let neighbors = [cur - 1, cur + 1, cur - targetW, cur + targetW]
                    for n in neighbors {
                        guard n >= 0, n < pixelCount, !visited[n], mask[n] else { continue }
                        let ny = n / targetW
                        let nx = n - ny * targetW
                        if abs(nx - cx) + abs(ny - cy) == 1 {
                            visited[n] = true
                            queue.append(n)
                        }
                    }
                }

                guard area >= minArea, area <= maxArea else { continue }
                let bw = maxX - minX + 1
                let bh = maxY - minY + 1
                let aspect = Double(max(bw, bh)) / Double(max(min(bw, bh), 1))
                let fillRatio = Double(area) / Double(max(bw * bh, 1))
                // Reject long thin wall seams / panel lines and sparse noise
                guard aspect <= 4.2, fillRatio >= 0.22 else { continue }

                blobs.append(RawBlob(
                    minX: minX, maxX: maxX, minY: minY, maxY: maxY,
                    area: area,
                    avgDeltaE: dESum / Double(area),
                    avgSat: satSum / Double(area)
                ))
            }
        }

        // 4. Convert top blobs to normalized ScannedHolds, deduplicating closely overlapping fragments
        let ranked = blobs.sorted { ($0.avgDeltaE * (0.6 + $0.avgSat)) > ($1.avgDeltaE * (0.6 + $1.avgSat)) }
        var holds: [ScannedHold] = []

        for blob in ranked {
            guard holds.count < 36 else { break }
            let wNorm = Double(blob.maxX - blob.minX + 1) / Double(targetW)
            let hNorm = Double(blob.maxY - blob.minY + 1) / Double(targetH)
            guard wNorm >= 0.022, hNorm >= 0.022, wNorm <= 0.26, hNorm <= 0.26 else { continue }
            let cx = (Double(blob.minX + blob.maxX) / 2.0) / Double(targetW)
            let cy = (Double(blob.minY + blob.maxY) / 2.0) / Double(targetH)

            // Skip if center falls inside an already-kept stronger hold
            if holds.contains(where: { hypot($0.x - cx, $0.y - cy) < max($0.w, $0.h) * 0.55 }) {
                continue
            }

            let sizeNorm = (wNorm + hNorm) / 2.0
            let holdType: String = sizeNorm > 0.11 ? "Volume" : (sizeNorm > 0.065 ? "Jug" : (sizeNorm > 0.042 ? "Crimp" : "Foot Chip"))
            let conf = min(0.98, max(0.55, blob.avgDeltaE / 65.0))

            holds.append(ScannedHold(
                id: "auto-\(holds.count + 1)",
                x: cx,
                y: cy,
                w: wNorm,
                h: hNorm,
                colorName: "Hold",
                colorHex: 0xD9FF52,
                holdType: holdType,
                confidence: conf,
                isStartCandidate: cy > 0.72,
                isManual: false,
                inActiveRoute: true
            ))
        }

        return holds
    }
}
