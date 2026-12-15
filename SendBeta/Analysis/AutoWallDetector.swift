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

    /// Annotation-guided hold detection: uses the climber's tapped seed annotations (from video markers,
    /// route photo steps, or manual holds) to sample the target hold color(s) in CIELAB, trace exact
    /// hold-shaped contours around every seed, and find ALL matching-color holds across the wall—even
    /// dark, pale, or shadowed holds missed by generic contrast scanning—while ignoring `rejectedPoints`.
    static func detectGuided(
        in image: UIImage,
        seedPoints: [NormPoint],
        rejectedPoints: [NormPoint] = [],
        cmPerNormUnit: Double? = nil
    ) async -> WallDetectionResult {
        let quality = WallImageQualityChecker.analyze(image)
        guard !seedPoints.isEmpty else {
            return await detect(in: image, cmPerNormUnit: cmPerNormUnit)
        }
        let guidedHolds = await Task.detached(priority: .userInitiated) {
            detectGuidedLocally(in: image, seedPoints: seedPoints, rejectedPoints: rejectedPoints)
        }.value
        let (colored, clusters) = HoldColorClusterer.cluster(
            holds: guidedHolds,
            in: image,
            cmPerNormUnit: cmPerNormUnit
        )
        // All guided holds match the user's annotated route color, so keep them active
        let active = colored.map { h -> ScannedHold in
            var copy = h
            copy.inActiveRoute = true
            return copy
        }
        return WallDetectionResult(
            holds: active,
            clusters: clusters,
            quality: quality,
            source: .onDeviceColorContrast,
            primaryClusterId: clusters.first?.id
        )
    }

    /// Pure on-device guided region-grow detector seeded by user annotations.
    static func detectGuidedLocally(
        in image: UIImage,
        seedPoints: [NormPoint],
        rejectedPoints: [NormPoint] = []
    ) -> [ScannedHold] {
        guard let cg = image.cgImage, !seedPoints.isEmpty else { return [] }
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

        for y in 0..<targetH {
            for x in 0..<targetW {
                let i = y * targetW + x
                let off = y * bytesPerRow + x * 4
                let r = Double(rgba[off]) / 255.0
                let g = Double(rgba[off + 1]) / 255.0
                let b = Double(rgba[off + 2]) / 255.0
                let maxC = max(r, g, b), minC = min(r, g, b)
                labs[i] = HoldColorClusterer.rgbToLab(r: r, g: g, b: b)
                sats[i] = maxC > 0 ? (maxC - minC) / maxC : 0
                vals[i] = maxC
            }
        }

        // 1. Sample each user annotation seed's interior CIELAB color (preferring non-chalk pixels near the tap)
        var seedLabs: [HoldColorClusterer.LAB] = []
        for pt in seedPoints {
            let cx = min(max(Int((pt.x * Double(targetW)).rounded()), 1), targetW - 2)
            let cy = min(max(Int((pt.y * Double(targetH)).rounded()), 1), targetH - 2)
            var lSum = 0.0, aSum = 0.0, bSum = 0.0, n = 0.0
            var fbL = 0.0, fbA = 0.0, fbB = 0.0, fbN = 0.0
            for dy in -4...4 {
                for dx in -4...4 {
                    let nx = cx + dx, ny = cy + dy
                    guard nx >= 0, nx < targetW, ny >= 0, ny < targetH else { continue }
                    let i = ny * targetW + nx
                    let lab = labs[i]
                    fbL += lab.l; fbA += lab.a; fbB += lab.b; fbN += 1
                    // Skip glare/chalk if non-chalk pixels exist at the seed
                    if vals[i] > 0.88 && sats[i] < 0.14 { continue }
                    lSum += lab.l; aSum += lab.a; bSum += lab.b; n += 1
                }
            }
            if n > 0 {
                seedLabs.append(.init(l: lSum / n, a: aSum / n, b: bSum / n))
            } else if fbN > 0 {
                seedLabs.append(.init(l: fbL / fbN, a: fbA / fbN, b: fbB / fbN))
            }
        }
        guard !seedLabs.isEmpty else { return [] }

        // 2. Build guided foreground mask: pixels close in CIELAB to any user seed color
        var mask = [Bool](repeating: false, count: pixelCount)
        let colorTolerance = 20.0
        for i in 0..<pixelCount {
            let lab = labs[i]
            if seedLabs.contains(where: { HoldColorClusterer.deltaE(lab, $0) <= colorTolerance }) {
                mask[i] = true
            }
        }

        // 3. Connected-component extraction around matching regions
        var visited = [Bool](repeating: false, count: pixelCount)
        var queue = [Int]()
        queue.reserveCapacity(512)
        var holds: [ScannedHold] = []

        let minArea = max(14, pixelCount / 6500)
        let maxArea = pixelCount / 10

        for y in 1..<(targetH - 1) {
            for x in 1..<(targetW - 1) {
                let start = y * targetW + x
                guard mask[start], !visited[start] else { continue }
                visited[start] = true
                queue.removeAll(keepingCapacity: true)
                queue.append(start)
                var head = 0

                var minX = x, maxX = x, minY = y, maxY = y
                var pixels: [(x: Int, y: Int)] = []
                pixels.reserveCapacity(128)

                while head < queue.count {
                    let cur = queue[head]
                    head += 1
                    let cy = cur / targetW
                    let cx = cur - cy * targetW
                    pixels.append((cx, cy))
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }

                    for n in [cur - 1, cur + 1, cur - targetW, cur + targetW] {
                        guard n >= 0, n < pixelCount, !visited[n], mask[n] else { continue }
                        let ny = n / targetW
                        let nx = n - ny * targetW
                        if abs(nx - cx) + abs(ny - cy) == 1 {
                            visited[n] = true
                            queue.append(n)
                        }
                    }
                }

                let area = pixels.count
                guard area >= minArea, area <= maxArea else { continue }
                let bw = maxX - minX + 1
                let bh = maxY - minY + 1
                let aspect = Double(max(bw, bh)) / Double(max(min(bw, bh), 1))
                let fill = Double(area) / Double(max(bw * bh, 1))
                guard aspect <= 5.0, fill >= 0.18 else { continue }

                var sx = 0.0, sy = 0.0
                for p in pixels { sx += Double(p.x); sy += Double(p.y) }
                let cxPx = sx / Double(area)
                let cyPx = sy / Double(area)
                let cx = cxPx / Double(targetW)
                let cy = cyPx / Double(targetH)
                let wNorm = Double(bw) / Double(targetW)
                let hNorm = Double(bh) / Double(targetH)
                guard wNorm >= 0.012, hNorm >= 0.012, wNorm <= 0.30, hNorm <= 0.30 else { continue }

                // Skip holds the user explicitly rejected
                if rejectedPoints.contains(where: { hypot($0.x - cx, $0.y - cy) <= max(0.04, max(wNorm, hNorm) * 0.6) }) {
                    continue
                }
                if holds.contains(where: { hypot($0.x - cx, $0.y - cy) < min(max($0.w, $0.h), max(wNorm, hNorm)) * 0.35 }) {
                    continue
                }

                let contour = extractHoldContour(pixels: pixels, cxPx: cxPx, cyPx: cyPx, width: targetW, height: targetH)
                let sizeNorm = (wNorm + hNorm) / 2.0
                let holdType: String = sizeNorm > 0.11 ? "Volume" : (sizeNorm > 0.062 ? "Jug" : (sizeNorm > 0.036 ? "Crimp" : "Foot Chip"))
                let nearSeed = seedPoints.contains { hypot($0.x - cx, $0.y - cy) <= max(0.05, max(wNorm, hNorm) * 0.7) }

                holds.append(ScannedHold(
                    id: "guided-\(holds.count + 1)",
                    x: cx,
                    y: cy,
                    w: wNorm,
                    h: hNorm,
                    colorName: "Route",
                    colorHex: 0xD9FF52,
                    holdType: holdType,
                    confidence: nearSeed ? 0.99 : 0.88,
                    isStartCandidate: cy > 0.72,
                    isManual: nearSeed,
                    inActiveRoute: true,
                    contour: contour
                ))
            }
        }

        // Ensure every user seed point has a hold even if it was smaller than minArea
        for (idx, pt) in seedPoints.enumerated() {
            let covered = holds.contains { hypot($0.x - pt.x, $0.y - pt.y) <= max(0.045, max($0.w, $0.h) * 0.7) }
            if !covered {
                holds.append(ScannedHold(
                    id: "seed-\(idx + 1)",
                    x: pt.x, y: pt.y, w: 0.05, h: 0.05,
                    colorName: "Route", colorHex: 0xD9FF52,
                    holdType: "Crimp", confidence: 1.0,
                    isStartCandidate: pt.y > 0.72,
                    isManual: true, inActiveRoute: true
                ))
            }
        }

        return Array(holds.prefix(120))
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
