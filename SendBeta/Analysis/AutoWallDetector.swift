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
///  3. Built-in high-resolution offline CIELAB wall-contrast detector with local shadow adaptation,
///     color-coherent hold separation, chalk sealing, and real hold-shaped contour extraction.
enum AutoWallDetector {

    /// Detects holds on a wall photo, extracts each hold's real polygon contour, clusters them by color
    /// (ignoring chalk & wall background), and marks the strongest candidate cluster as active.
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

        // 3. Built-in offline CIELAB wall-contrast detector with real hold-shaped contour extraction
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
            let contour: [NormPoint]? = (h["contour"] as? [[String: Double]])?.compactMap { p in
                guard let px = p["x"], let py = p["y"] else { return nil }
                return NormPoint(x: px, y: py)
            }
            return ScannedHold(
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
                inActiveRoute: true,
                contour: contour
            )
        }
    }

    /// High-accuracy offline climbing-hold detector:
    /// 1. Downscales to 360px wide so even small foot chips and crimps stay crisp.
    /// 2. Estimates local wall-panel color over a 4×4 tile grid (handling overhangs, shadows, and spotlights).
    /// 3. Builds a foreground hold mask (rejecting white chalk & spotlight glare) and seals tiny chalk holes.
    /// 4. Runs **color-coherent** region growing (`deltaE <= 22` between neighbors) so touching holds of
    ///    different colors separate cleanly into individual holds.
    /// 5. Extracts an accurate radial boundary polygon (`contour: [NormPoint]`) shaped like each hold.
    static func detectHoldBlobsLocally(in image: UIImage) -> [ScannedHold] {
        guard let cg = image.cgImage else { return [] }
        let targetW = 360
        let targetH = max(200, Int((Double(cg.height) / Double(max(cg.width, 1))) * Double(targetW)))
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

        // 1. Convert pixels to CIELAB & gather local 4×4 tile neutral wall samples
        let gridN = 4
        var tileLs = Array(repeating: [Double](), count: gridN * gridN)
        var tileAs = Array(repeating: [Double](), count: gridN * gridN)
        var tileBs = Array(repeating: [Double](), count: gridN * gridN)
        var globalLs: [Double] = []
        var globalAs: [Double] = []
        var globalBs: [Double] = []

        for y in 0..<targetH {
            let ty = min(gridN - 1, y * gridN / targetH)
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

                if sat < 0.22 && maxC > 0.10 && maxC < 0.92 && (x % 2 == 0) && (y % 2 == 0) {
                    let tx = min(gridN - 1, x * gridN / targetW)
                    let tIdx = ty * gridN + tx
                    tileLs[tIdx].append(lab.l)
                    tileAs[tIdx].append(lab.a)
                    tileBs[tIdx].append(lab.b)
                    globalLs.append(lab.l)
                    globalAs.append(lab.a)
                    globalBs.append(lab.b)
                }
            }
        }

        func median(_ arr: inout [Double], fallback: Double) -> Double {
            guard !arr.isEmpty else { return fallback }
            arr.sort()
            return arr[arr.count / 2]
        }

        let globalWall = HoldColorClusterer.LAB(
            l: median(&globalLs, fallback: 60),
            a: median(&globalAs, fallback: 0),
            b: median(&globalBs, fallback: 0)
        )

        var tileWalls = [HoldColorClusterer.LAB](repeating: globalWall, count: gridN * gridN)
        for t in 0..<(gridN * gridN) {
            if tileLs[t].count >= 25 {
                tileWalls[t] = HoldColorClusterer.LAB(
                    l: median(&tileLs[t], fallback: globalWall.l),
                    a: median(&tileAs[t], fallback: globalWall.a),
                    b: median(&tileBs[t], fallback: globalWall.b)
                )
            }
        }

        func localWallBg(x: Int, y: Int) -> HoldColorClusterer.LAB {
            // Bilinear blend across tile centers so panel transitions stay smooth
            let fx = (Double(x) / Double(targetW)) * Double(gridN) - 0.5
            let fy = (Double(y) / Double(targetH)) * Double(gridN) - 0.5
            let x0 = min(max(Int(floor(fx)), 0), gridN - 1)
            let y0 = min(max(Int(floor(fy)), 0), gridN - 1)
            let x1 = min(x0 + 1, gridN - 1)
            let y1 = min(y0 + 1, gridN - 1)
            let tx = min(max(fx - Double(x0), 0), 1)
            let ty = min(max(fy - Double(y0), 0), 1)

            let c00 = tileWalls[y0 * gridN + x0]
            let c10 = tileWalls[y0 * gridN + x1]
            let c01 = tileWalls[y1 * gridN + x0]
            let c11 = tileWalls[y1 * gridN + x1]

            let l = (c00.l * (1 - tx) + c10.l * tx) * (1 - ty) + (c01.l * (1 - tx) + c11.l * tx) * ty
            let a = (c00.a * (1 - tx) + c10.a * tx) * (1 - ty) + (c01.a * (1 - tx) + c11.a * tx) * ty
            let b = (c00.b * (1 - tx) + c10.b * tx) * (1 - ty) + (c01.b * (1 - tx) + c11.b * tx) * ty
            return HoldColorClusterer.LAB(l: l, a: a, b: b)
        }

        // 2. Build foreground hold mask with local wall-background contrast + chroma sensitivity
        var mask = [Bool](repeating: false, count: pixelCount)
        var deltaWall = [Double](repeating: 0, count: pixelCount)

        for y in 0..<targetH {
            for x in 0..<targetW {
                let i = y * targetW + x
                let maxC = vals[i], sat = sats[i]
                // Reject white chalk smudges & overhead spotlight glare
                if maxC > 0.84 && sat < 0.17 { continue }
                let bg = localWallBg(x: x, y: y)
                let dE = HoldColorClusterer.deltaE(labs[i], bg)
                deltaWall[i] = dE

                let isColorfulHold = sat >= 0.24 && dE >= 15.0
                let isDarkOrHighContrastHold = dE >= 30.0 && maxC < 0.86
                if isColorfulHold || isDarkOrHighContrastHold {
                    mask[i] = true
                }
            }
        }

        // 2b. Seal 1-pixel chalk holes inside holds (majority 3×3 fill on holes only)
        var sealed = mask
        for y in 1..<(targetH - 1) {
            for x in 1..<(targetW - 1) {
                let i = y * targetW + x
                if !mask[i] {
                    var onCount = 0
                    if mask[i - 1] { onCount += 1 }
                    if mask[i + 1] { onCount += 1 }
                    if mask[i - targetW] { onCount += 1 }
                    if mask[i + targetW] { onCount += 1 }
                    if onCount >= 3 { sealed[i] = true }
                }
            }
        }
        mask = sealed

        // 3. Color-coherent 4-connected region growing (separates touching holds of different colors!)
        var visited = [Bool](repeating: false, count: pixelCount)
        var queue = [Int]()
        queue.reserveCapacity(512)

        struct RawBlob {
            let minX: Int, maxX: Int, minY: Int, maxY: Int
            let area: Int
            let avgDeltaE: Double
            let avgSat: Double
            let pixels: [(x: Int, y: Int)]
        }
        var blobs: [RawBlob] = []

        // Lower minArea so small foot chips & crimps are captured alongside big jugs/volumes
        let minArea = max(18, pixelCount / 5500)
        let maxArea = pixelCount / 10

        for y in 1..<(targetH - 1) {
            for x in 1..<(targetW - 1) {
                let start = y * targetW + x
                guard mask[start], !visited[start] else { continue }

                visited[start] = true
                queue.removeAll(keepingCapacity: true)
                queue.append(start)
                var head = 0

                let seedLab = labs[start]
                var minX = x, maxX = x, minY = y, maxY = y
                var area = 0
                var dESum = 0.0
                var satSum = 0.0
                var blobPixels: [(x: Int, y: Int)] = []
                blobPixels.reserveCapacity(128)

                while head < queue.count {
                    let cur = queue[head]
                    head += 1
                    let cy = cur / targetW
                    let cx = cur - cy * targetW

                    area += 1
                    dESum += deltaWall[cur]
                    satSum += sats[cur]
                    blobPixels.append((cx, cy))
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }

                    let curLab = labs[cur]
                    let neighbors = [cur - 1, cur + 1, cur - targetW, cur + targetW]
                    for n in neighbors {
                        guard n >= 0, n < pixelCount, !visited[n], mask[n] else { continue }
                        let ny = n / targetW
                        let nx = n - ny * targetW
                        guard abs(nx - cx) + abs(ny - cy) == 1 else { continue }

                        // Color-coherent check: allow smooth shading across one hold, split touching different-color holds
                        let nLab = labs[n]
                        let stepDiff = HoldColorClusterer.deltaE(curLab, nLab)
                        let seedDiff = HoldColorClusterer.deltaE(seedLab, nLab)
                        // Allow sealed white chalk bridges inside a hold to connect if neighbor step is small
                        let isChalkPixel = vals[n] > 0.78 && sats[n] < 0.22
                        if isChalkPixel || (stepDiff <= 22.0 && seedDiff <= 38.0) {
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
                // Reject thin wall panel seams and sparse texture speckles
                guard aspect <= 4.8, fillRatio >= 0.20 else { continue }

                blobs.append(RawBlob(
                    minX: minX, maxX: maxX, minY: minY, maxY: maxY,
                    area: area,
                    avgDeltaE: dESum / Double(area),
                    avgSat: satSum / Double(area),
                    pixels: blobPixels
                ))
            }
        }

        // 4. Rank holds & build real hold-shaped radial contour polygons (up to 120 holds for full walls!)
        let ranked = blobs.sorted { ($0.avgDeltaE * (0.65 + $0.avgSat)) > ($1.avgDeltaE * (0.65 + $1.avgSat)) }
        var holds: [ScannedHold] = []

        for blob in ranked {
            guard holds.count < 120 else { break }
            let wNorm = Double(blob.maxX - blob.minX + 1) / Double(targetW)
            let hNorm = Double(blob.maxY - blob.minY + 1) / Double(targetH)
            guard wNorm >= 0.012, hNorm >= 0.012, wNorm <= 0.30, hNorm <= 0.30 else { continue }

            // Use pixel centroid so odd-shaped holds (L-shaped jugs, pinches, volumes) stay centered on mass
            var sumX = 0.0, sumY = 0.0
            for p in blob.pixels {
                sumX += Double(p.x)
                sumY += Double(p.y)
            }
            let cxPx = sumX / Double(blob.pixels.count)
            let cyPx = sumY / Double(blob.pixels.count)
            let cx = cxPx / Double(targetW)
            let cy = cyPx / Double(targetH)

            // Only deduplicate nearly identical duplicate centers (don't suppress close real holds!)
            if holds.contains(where: { hypot($0.x - cx, $0.y - cy) < min(max($0.w, $0.h), max(wNorm, hNorm)) * 0.35 }) {
                continue
            }

            let contour = extractHoldContour(
                pixels: blob.pixels,
                cxPx: cxPx,
                cyPx: cyPx,
                width: targetW,
                height: targetH
            )

            let sizeNorm = (wNorm + hNorm) / 2.0
            let holdType: String = sizeNorm > 0.11 ? "Volume" : (sizeNorm > 0.062 ? "Jug" : (sizeNorm > 0.036 ? "Crimp" : "Foot Chip"))
            let conf = min(0.99, max(0.55, blob.avgDeltaE / 60.0))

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
                inActiveRoute: true,
                contour: contour
            ))
        }

        return holds
    }

    /// Traces the outer silhouette of a hold's pixel mask across 18 angular sectors around its centroid,
    /// producing a clean, closed polygon outline reshaped to match the real hold (jugs, slopers, pinches, volumes).
    static func extractHoldContour(
        pixels: [(x: Int, y: Int)],
        cxPx: Double,
        cyPx: Double,
        width: Int,
        height: Int,
        sectors: Int = 18
    ) -> [NormPoint] {
        guard pixels.count >= 6 else { return [] }
        var maxDist = [Double](repeating: -1, count: sectors)
        var bestPt = [(x: Double, y: Double)?](repeating: nil, count: sectors)
        let twoPi = Double.pi * 2.0

        for p in pixels {
            let dx = Double(p.x) - cxPx
            let dy = Double(p.y) - cyPx
            let d = hypot(dx, dy)
            var angle = atan2(dy, dx)
            if angle < 0 { angle += twoPi }
            let bucket = min(sectors - 1, Int((angle / twoPi) * Double(sectors)))
            if d > maxDist[bucket] {
                maxDist[bucket] = d
                bestPt[bucket] = (Double(p.x), Double(p.y))
            }
        }

        // Convert populated sector extrema into normalized points and lightly smooth 1-2-1 around the loop
        let raw: [NormPoint] = bestPt.compactMap { pt in
            guard let pt else { return nil }
            return NormPoint(
                x: min(max(pt.x / Double(width), 0), 1),
                y: min(max(pt.y / Double(height), 0), 1)
            )
        }
        guard raw.count >= 4 else { return raw }

        let n = raw.count
        return (0..<n).map { i in
            let prev = raw[(i - 1 + n) % n]
            let cur = raw[i]
            let next = raw[(i + 1) % n]
            return NormPoint(
                x: (prev.x + cur.x * 2.5 + next.x) / 4.5,
                y: (prev.y + cur.y * 2.5 + next.y) / 4.5
            )
        }
    }
}
