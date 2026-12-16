import UIKit
import AVFoundation
import Vision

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
        let upright = image.normalizedUpImage()
        let quality = WallImageQualityChecker.analyze(upright)

        // 1. Try bundled Core ML YOLO model first (supports YOLO-Seg masks & boxes)
        if let mlHolds = OnDeviceHoldDetector.detectHolds(in: upright), !mlHolds.isEmpty {
            return finalize(rawHolds: mlHolds, image: upright, quality: quality, cmPerNormUnit: cmPerNormUnit, source: .coreML)
        }

        // 2. Try configured remote `/api/scan-wall` backend (YOLOv11-Seg + OpenCV)
        if let url = resolvedEndpointURL(base: remoteEndpoint, path: "/api/scan-wall"),
           let apiHolds = await detectViaAPI(image: upright, url: url),
           !apiHolds.isEmpty {
            return finalize(rawHolds: apiHolds, image: upright, quality: quality, cmPerNormUnit: cmPerNormUnit, source: .remoteAPI)
        }

        // 3. Built-in offline CIELAB wall-contrast detector with Moore contour tracing + Douglas-Peucker simplification
        let localHolds = await Task.detached(priority: .userInitiated) {
            detectHoldBlobsLocally(in: upright)
        }.value

        return finalize(
            rawHolds: localHolds,
            image: upright,
            quality: quality,
            cmPerNormUnit: cmPerNormUnit,
            source: .onDeviceColorContrast
        )
    }

    /// Crux-style single-hold Magic Wand recognizer:
    /// Runs in exact pixel-square coordinates on a local patch around the tap using:
    /// 1. 3×3 Gaussian-smoothed CIELAB + Multi-Channel LAB Sobel gradient (catches both color rims & 3D shadow creases),
    /// 2. Min-Heap Geodesic Fast Marching (Dijkstra) with strict hue-rotation & shadow-crease barriers (stops wall leaks
    ///    even for yellow holds on yellow-painted walls, and prevents grabbing adjacent black holds),
    /// 3. Multi-threshold Boundary-Energy Optimal Cut selection (picks the cut whose perimeter maximizes LAB gradient +
    ///    local interior-vs-exterior contrast + hold compactness after morphological close+open),
    /// 4. Moore-Neighbor contour tracing + Douglas-Peucker + Chaikin smoothing + aspect-true rim padding.
    static func segmentSingleHold(
        in image: UIImage,
        at tapPoint: NormPoint,
        role: HoldRole = .hand
    ) -> ScannedHold {
        let upright = image.normalizedUpImage()
        guard let cg = upright.cgImage, cg.width >= 32, cg.height >= 32 else {
            return fallbackManualHold(at: tapPoint, imageSize: upright.size, role: role)
        }

        // Preserve exact square pixel aspect ratio (zero vertical oval stretching on portrait photos)
        let targetW = min(max(cg.width, 160), 480)
        let targetH = max(160, Int((Double(cg.height) / Double(max(cg.width, 1)) * Double(targetW)).rounded()))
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
        ) else {
            return fallbackManualHold(at: tapPoint, imageSize: upright.size, role: role)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        let sxFull = min(max(Int((tapPoint.x * Double(targetW)).rounded()), 1), targetW - 2)
        let syFull = min(max(Int((tapPoint.y * Double(targetH)).rounded()), 1), targetH - 2)

        // Local square ROI centered on tap (big enough for large jugs/volumes, tight enough to stay local)
        let roiHalf = min(max(Int(Double(min(targetW, targetH)) * 0.165), 42), 116)
        let x0 = max(0, sxFull - roiHalf)
        let x1 = min(targetW - 1, sxFull + roiHalf)
        let y0 = max(0, syFull - roiHalf)
        let y1 = min(targetH - 1, syFull + roiHalf)
        let pw = x1 - x0 + 1
        let ph = y1 - y0 + 1
        let pCount = pw * ph
        let lx0 = sxFull - x0
        let ly0 = syFull - y0
        guard pw >= 16, ph >= 16 else {
            return fallbackManualHold(at: tapPoint, imageSize: upright.size, role: role)
        }

        // 1. Extract raw CIELAB + HSV inside local ROI
        var rawL = [Double](repeating: 0, count: pCount)
        var rawA = [Double](repeating: 0, count: pCount)
        var rawB = [Double](repeating: 0, count: pCount)
        var sats = [Double](repeating: 0, count: pCount)
        var vals = [Double](repeating: 0, count: pCount)
        var rawR = [Double](repeating: 0, count: pCount)
        var rawG = [Double](repeating: 0, count: pCount)
        var rawBl = [Double](repeating: 0, count: pCount)

        for y in 0..<ph {
            let fy = y0 + y
            for x in 0..<pw {
                let fx = x0 + x
                let i = y * pw + x
                let off = fy * bytesPerRow + fx * 4
                let r = Double(rgba[off]) / 255.0
                let g = Double(rgba[off + 1]) / 255.0
                let b = Double(rgba[off + 2]) / 255.0
                let maxC = max(r, g, b), minC = min(r, g, b)
                let lab = HoldColorClusterer.rgbToLab(r: r, g: g, b: b)
                rawL[i] = lab.l; rawA[i] = lab.a; rawB[i] = lab.b
                sats[i] = maxC > 0 ? (maxC - minC) / maxC : 0
                vals[i] = maxC
                rawR[i] = r; rawG[i] = g; rawBl[i] = b
            }
        }

        // 2. Light 3×3 Gaussian smooth on LAB to suppress gritty wall texture while keeping hold rims crisp
        let smL = blur3x3(rawL, w: pw, h: ph)
        let smA = blur3x3(rawA, w: pw, h: ph)
        let smB = blur3x3(rawB, w: pw, h: ph)

        // 3. Multi-channel LAB Sobel gradient (normalized to per-pixel ΔE/px)
        var edges = [Double](repeating: 0, count: pCount)
        if pw > 2 && ph > 2 {
            for y in 1..<(ph - 1) {
                for x in 1..<(pw - 1) {
                    let i = y * pw + x
                    let gL = sobelAt(smL, i: i, w: pw)
                    let gA = sobelAt(smA, i: i, w: pw)
                    let gB = sobelAt(smB, i: i, w: pw)
                    edges[i] = sqrt(gL * gL + 1.8 * (gA * gA + gB * gB))
                }
            }
        }

        // 4. Tight 3×3 seed sampling right at the tap (never spills outside tiny foot chips)
        var lSum = 0.0, aSum = 0.0, bSum = 0.0, satSum = 0.0, n = 0.0
        var rSum = 0.0, gSum = 0.0, blSum = 0.0
        var fbL = 0.0, fbA = 0.0, fbB = 0.0, fbN = 0.0
        for dy in -1...1 {
            for dx in -1...1 {
                let nx = lx0 + dx, ny = ly0 + dy
                guard nx >= 0, nx < pw, ny >= 0, ny < ph else { continue }
                let idx = ny * pw + nx
                fbL += smL[idx]; fbA += smA[idx]; fbB += smB[idx]; fbN += 1
                if vals[idx] > 0.92 && sats[idx] < 0.10 { continue }
                lSum += smL[idx]; aSum += smA[idx]; bSum += smB[idx]; satSum += sats[idx]; n += 1
                rSum += rawR[idx]; gSum += rawG[idx]; blSum += rawBl[idx]
            }
        }
        let seedLab: HoldColorClusterer.LAB = n > 0
            ? .init(l: lSum / n, a: aSum / n, b: bSum / n)
            : .init(l: fbL / max(fbN, 1), a: fbA / max(fbN, 1), b: fbB / max(fbN, 1))
        let seedC = hypot(seedLab.a, seedLab.b)
        let seedSat = n > 0 ? (satSum / n) : 0
        let seedIsColorful = seedC >= 16.0 && seedSat >= 0.20

        // 5. Min-Heap Geodesic Fast Marching (Dijkstra) from (lx0, ly0)
        // Floods the entire true hold (including 3D shaded facets) at low cost before hitting the sharp rim barrier.
        let maxPop = min(Int(Double(pCount) * 0.45), 6500)
        let maxDistCost = 220.0
        var dist = [Double](repeating: .infinity, count: pCount)
        var finalized = [Bool](repeating: false, count: pCount)
        let startIdx = ly0 * pw + lx0
        dist[startIdx] = 0

        var heap = MinCostHeap()
        heap.push(idx: startIdx, cost: 0)

        var popped: [(idx: Int, cost: Double)] = []
        popped.reserveCapacity(min(maxPop, 1600))

        while let top = heap.pop(), popped.count < maxPop {
            let cur = top.idx
            if finalized[cur] { continue }
            if top.cost > maxDistCost { break }
            finalized[cur] = true
            popped.append((cur, top.cost))

            let cy = cur / pw
            let cx = cur - cy * pw
            let curLab = HoldColorClusterer.LAB(l: smL[cur], a: smA[cur], b: smB[cur])

            // 4-connected neighbors
            let neighbors = [
                cx > 0 ? cur - 1 : -1,
                cx + 1 < pw ? cur + 1 : -1,
                cy > 0 ? cur - pw : -1,
                cy + 1 < ph ? cur + pw : -1
            ]

            for nIdx in neighbors where nIdx >= 0 && !finalized[nIdx] {
                let nLab = HoldColorClusterer.LAB(l: smL[nIdx], a: smA[nIdx], b: smB[nIdx])
                let stepDE = HoldColorClusterer.deltaE(curLab, nLab)

                let excessColor: Double
                let edgeWeight: Double
                var barrier = 0.0

                if seedIsColorful {
                    let nC = hypot(nLab.a, nLab.b)
                    let chromaDE = chromaWeightedDeltaE(seedLab, nLab)
                    let stepChroma = chromaWeightedDeltaE(curLab, nLab)

                    // Check hue consistency: lets 3D lit/shaded yellow facets stay united while blocking orange-brown wall!
                    var cosHue = 1.0
                    if nC >= 8.0 && seedC > 1e-3 {
                        cosHue = (seedLab.a * nLab.a + seedLab.b * nLab.b) / (seedC * nC)
                        if cosHue < 0.88 {
                            barrier += (0.88 - cosHue) * 110.0
                        }
                    }

                    // Chalk on top of hold is bright & low chroma; grey/dark wall is NOT bright
                    let isChalk = vals[nIdx] > 0.72 && sats[nIdx] < 0.22 && nLab.l >= max(58.0, seedLab.l - 18.0)
                    if !isChalk && nC < seedC * 0.38 {
                        barrier += (seedC * 0.38 - nC) * 2.5
                    }

                    // Strong shadow crease or dark wall below bright hold
                    let dL = seedLab.l - nLab.l
                    if dL > 32.0 {
                        barrier += (dL - 32.0) * 2.1
                    }
                    // Adjacent black hold barrier
                    if nLab.l < 22.0 && seedLab.l > 40.0 {
                        barrier += 85.0
                    }

                    // Dead-zone: same-hue 3D facets (chromaDE <= 18, cosHue >= 0.90) flood at near-zero cost!
                    let sameFacet = !isChalk && chromaDE <= 18.5 && cosHue >= 0.90 && dL <= 30.0 && nC >= seedC * 0.42
                    excessColor = isChalk ? 0.4 : (sameFacet ? max(0, chromaDE - 14.0) * 0.25 : max(0, chromaDE - 14.0) * 1.1)
                    // Only apply heavy edge penalty when stepping OUT of the hold's hue/chroma family
                    edgeWeight = sameFacet ? 0.30 : 1.55
                    let stepCost = 0.18 + edgeWeight * edges[nIdx] + excessColor + (sameFacet ? stepChroma * 0.20 : stepDE * 0.65) + barrier
                    let nextDist = top.cost + stepCost
                    if nextDist < dist[nIdx] {
                        dist[nIdx] = nextDist
                        heap.push(idx: nIdx, cost: nextDist)
                    }
                    continue
                } else {
                    // White / pale chalky / grey / black hold: strict full LAB + lightness separation
                    let fullDE = HoldColorClusterer.deltaE(seedLab, nLab)
                    let dL = abs(seedLab.l - nLab.l)
                    if dL > 22.0 {
                        barrier += (dL - 22.0) * 2.5
                    }
                    let nC = hypot(nLab.a, nLab.b)
                    if abs(nC - seedC) > 18.0 {
                        barrier += (abs(nC - seedC) - 18.0) * 2.0
                    }
                    excessColor = max(0, fullDE - 9.0) * 1.2
                    edgeWeight = 1.45
                }

                let stepCost = 0.22
                    + edgeWeight * edges[nIdx]
                    + excessColor
                    + 0.65 * stepDE
                    + barrier

                let nextDist = top.cost + stepCost
                if nextDist < dist[nIdx] {
                    dist[nIdx] = nextDist
                    heap.push(idx: nIdx, cost: nextDist)
                }
            }
        }

        // 6. Multi-Scale Optimal Cut Selection (pick the cut that best matches a compact, edge-aligned climbing hold)
        let candidateCounts = buildCandidateCutCounts(popped: popped)
        var bestPixels: [(x: Int, y: Int)]? = nil
        var bestScore = -Double.infinity

        for cutK in candidateCounts {
            var mask = [Bool](repeating: false, count: pCount)
            for j in 0..<cutK { mask[popped[j].idx] = true }

            // Close internal chalk/bolt holes (1-pass 3×3 majority fill)
            mask = morphClose3x3(mask, w: pw, h: ph)
            // Open thin 1-2px leaks along wall seams for medium/large blobs (keep tiny foot chips intact)
            if cutK >= 75 {
                mask = morphOpen3x3(mask, w: pw, h: ph)
            }
            // Keep ONLY the connected component containing the user's tap
            mask[startIdx] = true
            let comp = connectedComponent(in: mask, start: startIdx, w: pw, h: ph)
            let area = comp.pixels.count
            guard area >= 18, area <= Int(Double(pCount) * 0.52) else { continue }
            // Reject leaks touching the ROI border
            guard comp.borderHits <= 2 else { continue }

            let bw = comp.maxX - comp.minX + 1
            let bh = comp.maxY - comp.minY + 1
            let aspect = Double(max(bw, bh)) / Double(max(min(bw, bh), 1))
            let fillRatio = Double(area) / Double(max(bw * bh, 1))
            guard aspect <= 3.5, fillRatio >= 0.36 else { continue }

            // Compute perimeter, circularity, boundary gradient, and local interior-vs-exterior LAB contrast
            var perimCount = 0
            var gradSum = 0.0
            var ringContrastSum = 0.0
            var ringSamples = 0
            var interiorDistSum = 0.0

            let compSet = comp.mask
            for p in comp.pixels {
                let i = p.y * pw + p.x
                let pLab = HoldColorClusterer.LAB(l: smL[i], a: smA[i], b: smB[i])
                interiorDistSum += seedIsColorful ? chromaWeightedDeltaE(seedLab, pLab) : HoldColorClusterer.deltaE(seedLab, pLab)

                let isEdge = (p.x == 0 || p.x == pw - 1 || p.y == 0 || p.y == ph - 1)
                    || !compSet[i - 1] || !compSet[i + 1] || !compSet[i - pw] || !compSet[i + pw]
                if isEdge {
                    perimCount += 1
                    gradSum += edges[i]

                    // Measure immediate local exterior contrast 3px outside the boundary along outward normal
                    var outX = 0, outY = 0
                    if p.x > 0 && !compSet[i - 1] { outX -= 1 }
                    if p.x + 1 < pw && !compSet[i + 1] { outX += 1 }
                    if p.y > 0 && !compSet[i - pw] { outY -= 1 }
                    if p.y + 1 < ph && !compSet[i + pw] { outY += 1 }
                    let ex = p.x + outX * 3
                    let ey = p.y + outY * 3
                    if (outX != 0 || outY != 0), ex >= 0, ex < pw, ey >= 0, ey < ph {
                        let eIdx = ey * pw + ex
                        if !compSet[eIdx] {
                            let eLab = HoldColorClusterer.LAB(l: smL[eIdx], a: smA[eIdx], b: smB[eIdx])
                            let ringDiff = seedIsColorful
                                ? max(chromaWeightedDeltaE(pLab, eLab), HoldColorClusterer.deltaE(pLab, eLab) * 0.65)
                                : HoldColorClusterer.deltaE(pLab, eLab)
                            ringContrastSum += ringDiff
                            ringSamples += 1
                        }
                    }
                }
            }

            guard perimCount >= 8 else { continue }
            let circularity = (4.0 * .pi * Double(area)) / Double(perimCount * perimCount)
            // Reject skinny snakes, banana leaks, and irregular tentacles
            guard circularity >= 0.28 else { continue }

            let meanGrad = gradSum / Double(perimCount)
            let meanRingContrast = ringSamples > 0 ? (ringContrastSum / Double(ringSamples)) : 0
            let meanInteriorDist = interiorDistSum / Double(area)

            // Require real contrast against the local surrounding wall (rejects uniform wall taps)
            guard meanGrad >= 3.2 || meanRingContrast >= 10.5 else { continue }

            // Reward exterior wall contrast strongly so 2-tone 3D volumes wrap ALL facets instead of splitting at an internal ridge
            let compactFactor = 0.68 + 0.32 * min(circularity / 0.72, 1.0)
            let interiorExcess = max(0, meanInteriorDist - (seedIsColorful ? 15.0 : 10.0))
            let score = (meanGrad * 1.20 + meanRingContrast * 1.35) * compactFactor - interiorExcess * 0.90
            if score > bestScore {
                bestScore = score
                bestPixels = comp.pixels
            }
        }

        guard let winner = bestPixels, winner.count >= 18 else {
            return fallbackManualHold(at: tapPoint, imageSize: CGSize(width: targetW, height: targetH), role: role)
        }

        // 7. Convert patch pixels back to full-image pixel space, trace & smooth Crux-style contour
        let fullPixels = winner.map { (x: $0.x + x0, y: $0.y + y0) }
        var sumX = 0.0, sumY = 0.0
        var minFX = Int.max, maxFX = Int.min, minFY = Int.max, maxFY = Int.min
        for p in fullPixels {
            sumX += Double(p.x); sumY += Double(p.y)
            if p.x < minFX { minFX = p.x }
            if p.x > maxFX { maxFX = p.x }
            if p.y < minFY { minFY = p.y }
            if p.y > maxFY { maxFY = p.y }
        }
        let cxPx = sumX / Double(fullPixels.count)
        let cyPx = sumY / Double(fullPixels.count)
        let wNorm = Double(maxFX - minFX + 1) / Double(targetW)
        let hNorm = Double(maxFY - minFY + 1) / Double(targetH)

        guard wNorm <= 0.34, hNorm <= 0.34 else {
            return fallbackManualHold(at: tapPoint, imageSize: CGSize(width: targetW, height: targetH), role: role)
        }

        let rawContour = extractHoldContour(pixels: fullPixels, cxPx: cxPx, cyPx: cyPx, width: targetW, height: targetH)
        let smoothContour = chaikinSmoothClosed(rawContour, iterations: 1)
        // Uniform pixel-space outward margin (2.2 px in all directions — never stretched on portrait photos!)
        let paddedContour = expandContourUniformPixels(
            smoothContour,
            centerPx: CGPoint(x: cxPx, y: cyPx),
            marginPx: 2.2,
            width: Double(targetW),
            height: Double(targetH)
        )

        let rAvg = n > 0 ? rSum / n : 0.85
        let gAvg = n > 0 ? gSum / n : 1.0
        let bAvg = n > 0 ? blSum / n : 0.32
        let hex = (UInt32(min(max((rAvg * 255).rounded(), 0), 255)) << 16)
            | (UInt32(min(max((gAvg * 255).rounded(), 0), 255)) << 8)
            | UInt32(min(max((bAvg * 255).rounded(), 0), 255))
        let sizeNorm = (wNorm + hNorm) / 2.0
        let holdType: String = sizeNorm > 0.11 ? "Volume" : (sizeNorm > 0.062 ? "Jug" : (sizeNorm > 0.032 ? "Crimp" : "Foot Chip"))

        return ScannedHold(
            id: "wand-\(UUID().uuidString.prefix(8))",
            x: cxPx / Double(targetW),
            y: cyPx / Double(targetH),
            w: max(wNorm, 0.018),
            h: max(hNorm, 0.018),
            colorName: "Route",
            colorHex: hex,
            holdType: holdType,
            confidence: 0.98,
            isStartCandidate: role == .start,
            isManual: true,
            inActiveRoute: true,
            contour: paddedContour.count >= 3 ? paddedContour : nil,
            role: role
        )
    }

    /// Creates a clean, Crux-style smoothed vector hold from a user's finger-drawn freehand lasso loop.
    static func createFreehandHold(
        points: [NormPoint],
        role: HoldRole = .hand
    ) -> ScannedHold? {
        guard points.count >= 4 else { return nil }
        let simplified = douglasPeuckerNorm(points, epsilon: 0.0045)
        let base = simplified.count >= 3 ? simplified : points
        let smooth = chaikinSmoothClosed(base, iterations: 1)
        guard smooth.count >= 3 else { return nil }

        var minX = 1.0, maxX = 0.0, minY = 1.0, maxY = 0.0
        var sumX = 0.0, sumY = 0.0
        for p in smooth {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
            sumX += p.x; sumY += p.y
        }
        let cx = sumX / Double(smooth.count)
        let cy = sumY / Double(smooth.count)
        let w = max(maxX - minX, 0.016)
        let h = max(maxY - minY, 0.016)
        let sizeNorm = (w + h) / 2.0
        let holdType: String = sizeNorm > 0.11 ? "Volume" : (sizeNorm > 0.062 ? "Jug" : (sizeNorm > 0.032 ? "Crimp" : "Foot Chip"))

        return ScannedHold(
            id: "draw-\(UUID().uuidString.prefix(8))",
            x: cx, y: cy, w: w, h: h,
            colorName: "Route", colorHex: 0xFFFFFF,
            holdType: holdType, confidence: 1.0,
            isStartCandidate: role == .start,
            isManual: true, inActiveRoute: true,
            contour: smooth, role: role
        )
    }

    /// Creates a pixel-circular vector hold (great for tiny footholds & jib chips) with zero aspect distortion.
    static func createCircleHold(
        center: NormPoint,
        radiusX: Double,
        radiusY: Double,
        role: HoldRole = .hand
    ) -> ScannedHold {
        let rx = min(max(radiusX, 0.012), 0.25)
        let ry = min(max(radiusY, 0.012), 0.25)
        let contour = ScannedHold.circleContour(center: center, radiusX: rx, radiusY: ry, segments: 24)
        let sizeNorm = rx + ry
        let holdType: String = sizeNorm > 0.11 ? "Volume" : (sizeNorm > 0.062 ? "Jug" : (sizeNorm > 0.032 ? "Crimp" : "Foot Chip"))
        return ScannedHold(
            id: "circle-\(UUID().uuidString.prefix(8))",
            x: center.x, y: center.y, w: rx * 2, h: ry * 2,
            colorName: "Route", colorHex: 0xFFFFFF,
            holdType: holdType, confidence: 1.0,
            isStartCandidate: role == .start,
            isManual: true, inActiveRoute: true,
            contour: contour, role: role
        )
    }

    // MARK: - Single-Hold Segmentation Helpers

    private struct MinCostHeap {
        private var nodes: [(idx: Int, cost: Double)] = []
        mutating func push(idx: Int, cost: Double) {
            nodes.append((idx, cost))
            var i = nodes.count - 1
            while i > 0 {
                let p = (i - 1) >> 1
                if nodes[p].cost <= nodes[i].cost { break }
                nodes.swapAt(p, i)
                i = p
            }
        }
        mutating func pop() -> (idx: Int, cost: Double)? {
            guard !nodes.isEmpty else { return nil }
            let top = nodes[0]
            let last = nodes.removeLast()
            if !nodes.isEmpty {
                nodes[0] = last
                var i = 0
                let n = nodes.count
                while true {
                    let l = (i << 1) + 1
                    let r = l + 1
                    var smallest = i
                    if l < n && nodes[l].cost < nodes[smallest].cost { smallest = l }
                    if r < n && nodes[r].cost < nodes[smallest].cost { smallest = r }
                    if smallest == i { break }
                    nodes.swapAt(i, smallest)
                    i = smallest
                }
            }
            return top
        }
    }

    private static func blur3x3(_ src: [Double], w: Int, h: Int) -> [Double] {
        guard w >= 3, h >= 3 else { return src }
        var tmp = src
        for y in 0..<h {
            let row = y * w
            for x in 1..<(w - 1) {
                tmp[row + x] = (src[row + x - 1] + 2.0 * src[row + x] + src[row + x + 1]) * 0.25
            }
        }
        var out = tmp
        for y in 1..<(h - 1) {
            for x in 0..<w {
                let i = y * w + x
                out[i] = (tmp[i - w] + 2.0 * tmp[i] + tmp[i + w]) * 0.25
            }
        }
        return out
    }

    private static func sobelAt(_ ch: [Double], i: Int, w: Int) -> Double {
        let tl = ch[i - w - 1], tc = ch[i - w], tr = ch[i - w + 1]
        let ml = ch[i - 1],                     mr = ch[i + 1]
        let bl = ch[i + w - 1], bc = ch[i + w], br = ch[i + w + 1]
        let gx = (-tl + tr - 2.0 * ml + 2.0 * mr - bl + br) * 0.25
        let gy = (-tl - 2.0 * tc - tr + bl + 2.0 * bc + br) * 0.25
        return hypot(gx, gy)
    }

    private static func buildCandidateCutCounts(popped: [(idx: Int, cost: Double)]) -> [Int] {
        let total = popped.count
        guard total >= 24 else { return total >= 18 ? [total] : [] }
        var cuts = Set<Int>()
        // Geometric sweep from tiny foot chips (~24px) up to large volumes
        var k = 24.0
        while Int(k) < total {
            cuts.insert(Int(k))
            k = max(k + 18.0, k * 1.38)
        }
        cuts.insert(total)
        // Also add top cost-cliff indices (where Dijkstra crosses the hold's physical rim!)
        var jumps: [(idx: Int, delta: Double)] = []
        let stride = max(3, total / 120)
        var i = max(20, stride)
        while i < total {
            let d = popped[i].cost - popped[i - stride].cost
            jumps.append((i, d))
            i += stride
        }
        for j in jumps.sorted(by: { $0.delta > $1.delta }).prefix(4) {
            cuts.insert(j.idx)
        }
        return cuts.sorted()
    }

    private static func morphClose3x3(_ mask: [Bool], w: Int, h: Int) -> [Bool] {
        var dil = mask
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                if mask[i] || mask[i - 1] || mask[i + 1] || mask[i - w] || mask[i + w] {
                    dil[i] = true
                }
            }
        }
        var ero = [Bool](repeating: false, count: w * h)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                if dil[i] && dil[i - 1] && dil[i + 1] && dil[i - w] && dil[i + w] {
                    ero[i] = true
                }
            }
        }
        return ero
    }

    private static func morphOpen3x3(_ mask: [Bool], w: Int, h: Int) -> [Bool] {
        var ero = [Bool](repeating: false, count: w * h)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                if mask[i] && mask[i - 1] && mask[i + 1] && mask[i - w] && mask[i + w] {
                    ero[i] = true
                }
            }
        }
        var dil = ero
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                if ero[i] || ero[i - 1] || ero[i + 1] || ero[i - w] || ero[i + w] {
                    dil[i] = true
                }
            }
        }
        return dil
    }

    private static func connectedComponent(
        in mask: [Bool],
        start: Int,
        w: Int,
        h: Int
    ) -> (pixels: [(x: Int, y: Int)], mask: [Bool], minX: Int, maxX: Int, minY: Int, maxY: Int, borderHits: Int) {
        var compMask = [Bool](repeating: false, count: w * h)
        guard start >= 0, start < w * h, mask[start] else {
            return ([], compMask, 0, 0, 0, 0, 0)
        }
        var queue = [start]
        compMask[start] = true
        var head = 0
        var pixels: [(x: Int, y: Int)] = []
        pixels.reserveCapacity(256)
        var minX = start % w, maxX = minX, minY = start / w, maxY = minY
        var borderHits = 0

        while head < queue.count {
            let cur = queue[head]
            head += 1
            let cy = cur / w
            let cx = cur - cy * w
            pixels.append((cx, cy))
            if cx == 0 || cx == w - 1 || cy == 0 || cy == h - 1 { borderHits += 1 }
            if cx < minX { minX = cx }
            if cx > maxX { maxX = cx }
            if cy < minY { minY = cy }
            if cy > maxY { maxY = cy }

            if cx > 0 && mask[cur - 1] && !compMask[cur - 1] { compMask[cur - 1] = true; queue.append(cur - 1) }
            if cx + 1 < w && mask[cur + 1] && !compMask[cur + 1] { compMask[cur + 1] = true; queue.append(cur + 1) }
            if cy > 0 && mask[cur - w] && !compMask[cur - w] { compMask[cur - w] = true; queue.append(cur - w) }
            if cy + 1 < h && mask[cur + w] && !compMask[cur + w] { compMask[cur + w] = true; queue.append(cur + w) }
        }
        return (pixels, compMask, minX, maxX, minY, maxY, borderHits)
    }

    /// Chaikin corner-cutting smoothing for closed polygons (produces clean, rounded Crux-style hold silhouettes).
    static func chaikinSmoothClosed(_ pts: [NormPoint], iterations: Int = 1) -> [NormPoint] {
        guard pts.count >= 4, iterations > 0 else { return pts }
        var cur = pts
        for _ in 0..<iterations {
            var next: [NormPoint] = []
            next.reserveCapacity(cur.count * 2)
            let n = cur.count
            for i in 0..<n {
                let p = cur[i]
                let q = cur[(i + 1) % n]
                next.append(NormPoint(x: p.x * 0.75 + q.x * 0.25, y: p.y * 0.75 + q.y * 0.25))
                next.append(NormPoint(x: p.x * 0.25 + q.x * 0.75, y: p.y * 0.25 + q.y * 0.75))
            }
            // Only re-simplify if vertex count grows above 26 so small-hold rounded corners stay silky smooth
            if next.count > 26 {
                let reduced = douglasPeuckerNorm(next, epsilon: 0.0015)
                cur = reduced.count >= 6 ? reduced : next
            } else {
                cur = next
            }
        }
        return cur
    }

    private static func douglasPeuckerNorm(_ pts: [NormPoint], epsilon: Double) -> [NormPoint] {
        let cgPts = pts.map { CGPoint(x: $0.x, y: $0.y) }
        return douglasPeuckerClosed(cgPts, epsilon: epsilon).map { NormPoint(x: $0.x, y: $0.y) }
    }

    /// Expands a normalized contour outward by a uniform pixel distance `marginPx` (zero aspect distortion).
    static func expandContourUniformPixels(
        _ contour: [NormPoint],
        centerPx: CGPoint,
        marginPx: Double,
        width: Double,
        height: Double
    ) -> [NormPoint] {
        guard contour.count >= 3, marginPx > 0, width > 0, height > 0 else { return contour }
        return contour.map { pt in
            let px = pt.x * width
            let py = pt.y * height
            let dx = px - Double(centerPx.x)
            let dy = py - Double(centerPx.y)
            let dist = hypot(dx, dy)
            guard dist > 1e-4 else { return pt }
            return NormPoint(
                x: min(max((px + (dx / dist) * marginPx) / width, 0), 1),
                y: min(max((py + (dy / dist) * marginPx) / height, 0), 1)
            )
        }
    }

    /// CIEDE-inspired Hue/Chroma-weighted LAB distance:
    /// Tolerates 3D shading lightness & radial chroma drops across lit/shadowed pyramid volume facets
    /// while strongly separating different hold hues and neutral gray/beige walls.
    static func chromaWeightedDeltaE(_ p: HoldColorClusterer.LAB, _ q: HoldColorClusterer.LAB) -> Double {
        let dl = (p.l - q.l) * 0.35
        let da = p.a - q.a
        let db = p.b - q.b
        let c1 = hypot(p.a, p.b)
        let c2 = hypot(q.a, q.b)
        let dc = (c1 - c2) * 0.65
        let dhSq = max(0, da * da + db * db - (c1 - c2) * (c1 - c2))
        let dh = sqrt(dhSq) * 1.6
        return sqrt(dl * dl + dc * dc + dh * dh)
    }

    /// Computes a fast 3×3 Sobel gradient magnitude on the CIELAB L-channel to detect crisp 3D hold boundaries.
    static func computeSobelGradient(lumas: [Double], width: Int, height: Int) -> [Double] {
        var grad = [Double](repeating: 0, count: width * height)
        guard width > 2, height > 2 else { return grad }
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let tl = lumas[i - width - 1], tc = lumas[i - width], tr = lumas[i - width + 1]
                let ml = lumas[i - 1],                                mr = lumas[i + 1]
                let bl = lumas[i + width - 1], bc = lumas[i + width], br = lumas[i + width + 1]
                let gx = -tl + tr - 2 * ml + 2 * mr - bl + br
                let gy = -tl - 2 * tc - tr + bl + 2 * bc + br
                grad[i] = hypot(gx, gy)
            }
        }
        return grad
    }

    /// Gently expands a hold polygon outward by `marginNorm` so the white outline wraps cleanly around the
    /// hold's outer rim (Crux style) instead of cutting inside the hold texture.
    static func expandContour(_ contour: [NormPoint], center: NormPoint, marginNorm: Double) -> [NormPoint] {
        guard contour.count >= 3, marginNorm > 0 else { return contour }
        return contour.map { pt in
            let dx = pt.x - center.x
            let dy = pt.y - center.y
            let dist = hypot(dx, dy)
            guard dist > 1e-5 else { return pt }
            return NormPoint(
                x: min(max(pt.x + (dx / dist) * marginNorm, 0), 1),
                y: min(max(pt.y + (dy / dist) * marginNorm, 0), 1)
            )
        }
    }

    private static func fallbackManualHold(at pt: NormPoint, imageSize: CGSize = CGSize(width: 3, height: 4), role: HoldRole) -> ScannedHold {
        let w = max(Double(imageSize.width), 1)
        let h = max(Double(imageSize.height), 1)
        let minSide = min(w, h)
        let radiusPx = minSide * (role == .foot ? 0.022 : 0.028)
        return createCircleHold(center: pt, radiusX: radiusPx / w, radiusY: radiusPx / h, role: role)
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
        let upright = image.normalizedUpImage()
        let quality = WallImageQualityChecker.analyze(upright)
        guard !seedPoints.isEmpty else {
            return await detect(in: upright, cmPerNormUnit: cmPerNormUnit)
        }
        let guidedHolds = await Task.detached(priority: .userInitiated) {
            detectGuidedLocally(in: upright, seedPoints: seedPoints, rejectedPoints: rejectedPoints)
        }.value
        let (colored, clusters) = HoldColorClusterer.cluster(
            holds: guidedHolds,
            in: upright,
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

    /// Pure on-device guided region-grow detector seeded by user annotations:
    /// Uses chroma-weighted CIELAB matching so tapping 1–2 holds of a route finds bright, shadowed,
    /// and chalked holds of the same color family (including tiny foot chips and 3D volumes).
    static func detectGuidedLocally(
        in image: UIImage,
        seedPoints: [NormPoint],
        rejectedPoints: [NormPoint] = []
    ) -> [ScannedHold] {
        let upright = image.normalizedUpImage()
        guard let cg = upright.cgImage, !seedPoints.isEmpty else { return [] }
        let targetW = 480
        let targetH = max(260, Int((Double(cg.height) / Double(max(cg.width, 1))) * Double(targetW)))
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
        var seedSamples: [(lab: HoldColorClusterer.LAB, colorful: Bool)] = []
        for pt in seedPoints {
            let cx = min(max(Int((pt.x * Double(targetW)).rounded()), 1), targetW - 2)
            let cy = min(max(Int((pt.y * Double(targetH)).rounded()), 1), targetH - 2)
            var lSum = 0.0, aSum = 0.0, bSum = 0.0, satSum = 0.0, n = 0.0
            var fbL = 0.0, fbA = 0.0, fbB = 0.0, fbN = 0.0
            for dy in -4...4 {
                for dx in -4...4 {
                    let nx = cx + dx, ny = cy + dy
                    guard nx >= 0, nx < targetW, ny >= 0, ny < targetH else { continue }
                    let i = ny * targetW + nx
                    let lab = labs[i]
                    fbL += lab.l; fbA += lab.a; fbB += lab.b; fbN += 1
                    if vals[i] > 0.90 && sats[i] < 0.12 { continue }
                    lSum += lab.l; aSum += lab.a; bSum += lab.b; satSum += sats[i]; n += 1
                }
            }
            if n > 0 {
                seedSamples.append((.init(l: lSum / n, a: aSum / n, b: bSum / n), (satSum / n) >= 0.22))
            } else if fbN > 0 {
                seedSamples.append((.init(l: fbL / fbN, a: fbA / fbN, b: fbB / fbN), false))
            }
        }
        guard !seedSamples.isEmpty else { return [] }

        // 2. Build guided foreground mask using chroma-weighted CIELAB for colorful holds & full CIELAB for black/white holds
        var mask = [Bool](repeating: false, count: pixelCount)
        for i in 0..<pixelCount {
            let lab = labs[i]
            let matches = seedSamples.contains { seed in
                if seed.colorful {
                    return chromaWeightedDeltaE(lab, seed.lab) <= 23.0 && abs(lab.l - seed.lab.l) <= 44.0
                } else {
                    return HoldColorClusterer.deltaE(lab, seed.lab) <= 20.0
                }
            }
            if matches { mask[i] = true }
        }

        // Seal 1-pixel chalk & bolt holes inside matched holds
        var sealed = mask
        for y in 1..<(targetH - 1) {
            for x in 1..<(targetW - 1) {
                let i = y * targetW + x
                if !mask[i] {
                    var on = 0
                    if mask[i - 1] { on += 1 }
                    if mask[i + 1] { on += 1 }
                    if mask[i - targetW] { on += 1 }
                    if mask[i + targetW] { on += 1 }
                    if on >= 3 { sealed[i] = true }
                }
            }
        }
        mask = sealed

        // 3. Connected-component extraction around matching regions
        var visited = [Bool](repeating: false, count: pixelCount)
        var queue = [Int]()
        queue.reserveCapacity(512)
        var holds: [ScannedHold] = []

        let minArea = max(14, pixelCount / 8500)
        let maxArea = pixelCount / 12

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
                guard aspect <= 4.6, fill >= 0.22 else { continue }

                var sx = 0.0, sy = 0.0
                for p in pixels { sx += Double(p.x); sy += Double(p.y) }
                let cxPx = sx / Double(area)
                let cyPx = sy / Double(area)
                let cx = cxPx / Double(targetW)
                let cy = cyPx / Double(targetH)
                let wNorm = Double(bw) / Double(targetW)
                let hNorm = Double(bh) / Double(targetH)
                guard wNorm >= 0.010, hNorm >= 0.010, wNorm <= 0.28, hNorm <= 0.28 else { continue }

                if rejectedPoints.contains(where: { hypot($0.x - cx, $0.y - cy) <= max(0.04, max(wNorm, hNorm) * 0.6) }) {
                    continue
                }
                if holds.contains(where: { hypot($0.x - cx, $0.y - cy) < min(max($0.w, $0.h), max(wNorm, hNorm)) * 0.35 }) {
                    continue
                }

                let rawContour = extractHoldContour(pixels: pixels, cxPx: cxPx, cyPx: cyPx, width: targetW, height: targetH)
                let contour = expandContour(rawContour, center: NormPoint(x: cx, y: cy), marginNorm: 0.0035)
                let sizeNorm = (wNorm + hNorm) / 2.0
                let holdType: String = sizeNorm > 0.11 ? "Volume" : (sizeNorm > 0.062 ? "Jug" : (sizeNorm > 0.032 ? "Crimp" : "Foot Chip"))
                let nearSeed = seedPoints.contains { hypot($0.x - cx, $0.y - cy) <= max(0.05, max(wNorm, hNorm) * 0.7) }

                holds.append(ScannedHold(
                    id: "guided-\(holds.count + 1)",
                    x: cx,
                    y: cy,
                    w: wNorm,
                    h: hNorm,
                    colorName: "Route",
                    colorHex: 0xFFFFFF,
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
                holds.append(segmentSingleHold(in: upright, at: pt, role: pt.y > 0.72 ? .start : .hand))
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

    /// SAM 2 Cloud + Offline Magic Wand: calls `POST /api/magic-wand` (Meta SAM 2) when a Vision server
    /// is configured, and falls back immediately to our ~15ms on-device `segmentSingleHold` if offline.
    static func segmentSingleHoldAsync(
        in image: UIImage,
        at tapPoint: NormPoint,
        role: HoldRole = .hand,
        remoteEndpoint: String? = UserDefaults.standard.string(forKey: "scanWallEndpoint")
    ) async -> ScannedHold {
        let upright = image.normalizedUpImage()
        if let url = resolvedEndpointURL(base: remoteEndpoint, path: "/api/magic-wand"),
           let remoteHold = await segmentSingleHoldViaAPI(image: upright, at: tapPoint, role: role, url: url) {
            return remoteHold
        }
        return await Task.detached(priority: .userInitiated) {
            segmentSingleHold(in: upright, at: tapPoint, role: role)
        }.value
    }

    /// Resolves either a bare server base URL (`http://192.168.1.5:8000`) or a full `/api/scan-wall` URL
    /// into the requested endpoint path (`/api/scan-wall`, `/api/magic-wand`, `/health`).
    static func resolvedEndpointURL(base: String?, path: String) -> URL? {
        guard let raw = base?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        var normalized = raw
        if !normalized.hasPrefix("http://") && !normalized.hasPrefix("https://") {
            normalized = "http://\(normalized)"
        }
        while normalized.hasSuffix("/") { normalized.removeLast() }
        for suffix in ["/api/scan-wall", "/api/magic-wand", "/health"] {
            if normalized.hasSuffix(suffix) {
                normalized = String(normalized.dropLast(suffix.count))
                break
            }
        }
        return URL(string: normalized + path)
    }

    /// Pings `GET /health` on the configured Vision backend and returns a human-readable status string.
    static func checkVisionServerHealth(endpoint: String) async -> (ok: Bool, summary: String) {
        guard let url = resolvedEndpointURL(base: endpoint, path: "/health") else {
            return (false, "Enter a valid server URL (e.g. http://192.168.1.10:8000)")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return (false, "Server responded with an error")
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let yolo = (json["yolo_model"] as? String) ?? "OpenCV fallback"
                let sam = (json["sam_model"] as? String) ?? "GrabCut fallback"
                let device = (json["device"] as? String) ?? "cpu"
                return (true, "Connected (\(device)) · Scan: \(yolo) · Wand: \(sam)")
            }
            return (true, "Connected to Vision backend ✓")
        } catch {
            return (false, "Couldn't reach server: \(error.localizedDescription)")
        }
    }

    /// Downscales upright photo to `maxSide` (default 1024px) for sub-second network upload while keeping original untouched.
    static func resizedForInference(_ image: UIImage, maxSide: CGFloat = 1024) -> UIImage {
        let upright = image.normalizedUpImage()
        let longest = max(upright.size.width, upright.size.height)
        guard longest > maxSide, longest > 0 else { return upright }
        let ratio = maxSide / longest
        let target = CGSize(width: (upright.size.width * ratio).rounded(), height: (upright.size.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            upright.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    /// Parses a single hold JSON dictionary from either `/api/scan-wall` or `/api/magic-wand`,
    /// accepting contours in both `[[x, y]]` compact arrays and `[{"x": x, "y": y}]` objects.
    static func parseRemoteHold(_ h: [String: Any], index: Int, defaultRole: HoldRole? = nil) -> ScannedHold {
        let contour: [NormPoint]? = {
            if let pairs = h["contour"] as? [[NSNumber]] {
                let pts = pairs.compactMap { pair -> NormPoint? in
                    guard pair.count >= 2 else { return nil }
                    return NormPoint(
                        x: min(max(pair[0].doubleValue, 0), 1),
                        y: min(max(pair[1].doubleValue, 0), 1)
                    )
                }
                return pts.count >= 3 ? pts : nil
            }
            if let objs = h["contour"] as? [[String: NSNumber]] {
                let pts = objs.compactMap { p -> NormPoint? in
                    guard let px = p["x"]?.doubleValue, let py = p["y"]?.doubleValue else { return nil }
                    return NormPoint(x: min(max(px, 0), 1), y: min(max(py, 0), 1))
                }
                return pts.count >= 3 ? pts : nil
            }
            return nil
        }()

        let hex: UInt32 = {
            if let n = h["colorHex"] as? Int { return UInt32(max(0, n)) }
            if let s = h["colorHex"] as? String {
                let clean = s.replacingOccurrences(of: "#", with: "")
                if let parsed = UInt32(clean, radix: 16) { return parsed }
            }
            return 0xD9FF52
        }()

        let x = (h["x"] as? Double) ?? 0.5
        let y = (h["y"] as? Double) ?? 0.5
        let roleStr = h["role"] as? String
        let role = roleStr.flatMap(HoldRole.init(rawValue:)) ?? defaultRole

        return ScannedHold(
            id: (h["id"] as? String) ?? "api-\(index)-\(UUID().uuidString.prefix(5))",
            x: x,
            y: y,
            w: (h["w"] as? Double) ?? 0.06,
            h: (h["h"] as? Double) ?? 0.06,
            colorName: (h["colorName"] as? String) ?? "Hold",
            colorHex: hex,
            holdType: (h["holdType"] as? String) ?? "Jug",
            confidence: (h["confidence"] as? Double) ?? 0.9,
            isStartCandidate: (h["isStartCandidate"] as? Bool) ?? (role == .start || y > 0.72),
            isManual: defaultRole != nil,
            inActiveRoute: true,
            contour: contour,
            role: role
        )
    }

    private static func segmentSingleHoldViaAPI(
        image: UIImage,
        at tapPoint: NormPoint,
        role: HoldRole,
        url: URL
    ) async -> ScannedHold? {
        let resized = resizedForInference(image, maxSide: 1024)
        guard let jpeg = resized.jpegData(compressionQuality: 0.82) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "imageBase64": jpeg.base64EncodedString(),
            "tapX": tapPoint.x,
            "tapY": tapPoint.y,
            "role": role.rawValue,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawHold = json["hold"] as? [String: Any] else {
            return nil
        }
        return parseRemoteHold(rawHold, index: 0, defaultRole: role)
    }

    private static func detectViaAPI(image: UIImage, url: URL) async -> [ScannedHold]? {
        let res = await detectViaAPIWithMeta(image: image, url: url)
        return res?.holds
    }

    private static func detectViaAPIWithMeta(image: UIImage, url: URL) async -> (holds: [ScannedHold], modelName: String)? {
        let resized = resizedForInference(image, maxSide: 1280)
        guard let jpeg = resized.jpegData(compressionQuality: 0.90) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "imageBase64": jpeg.base64EncodedString(),
            "mimeType": "image/jpeg",
            "wallAngle": "Vertical",
            "confidence": Double(RoboflowHoldScanner.storedConfidencePercent) / 100.0
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawHolds = json["holds"] as? [[String: Any]] else {
            return nil
        }
        let modelName = (json["model"] as? String) ?? "Custom Server"
        let holds = rawHolds.enumerated().map { idx, h in
            parseRemoteHold(h, index: idx)
        }
        return (holds, modelName)
    }

    /// High-accuracy offline climbing-hold detector:
    /// 1. Downscales to 360px wide so even small foot chips and crimps stay crisp.
    /// 2. Estimates local wall-panel color over a 4×4 tile grid (handling overhangs, shadows, and spotlights).
    /// 3. Builds a foreground hold mask (rejecting white chalk & spotlight glare) and seals tiny chalk holes.
    /// 4. Runs **color-coherent** region growing (`deltaE <= 22` between neighbors) so touching holds of
    ///    different colors separate cleanly into individual holds.
    /// 5. Extracts an accurate radial boundary polygon (`contour: [NormPoint]`) shaped like each hold.
    static func detectHoldBlobsLocally(in image: UIImage) -> [ScannedHold] {
        let upright = image.normalizedUpImage()
        guard let cg = upright.cgImage else { return [] }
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

        // 2b. Morphological cleanup: close internal bolt/chalk holes + open stray 1-2px wall-texture spikes
        mask = morphClose3x3(mask, w: targetW, h: targetH)
        mask = morphOpen3x3(mask, w: targetW, h: targetH)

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

        // Lower minArea so small foot chips & crimps are captured; cap maxArea at 4.5% so painted wall faces/panels are excluded
        let minArea = max(18, pixelCount / 5500)
        let maxArea = Int(Double(pixelCount) * 0.045)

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
                var borderTouch = 0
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
                    if cx <= 1 || cx >= targetW - 2 || cy <= 1 || cy >= targetH - 2 { borderTouch += 1 }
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

                guard area >= minArea, area <= maxArea, borderTouch <= 10 else { continue }
                let bw = maxX - minX + 1
                let bh = maxY - minY + 1
                let aspect = Double(max(bw, bh)) / Double(max(min(bw, bh), 1))
                let fillRatio = Double(area) / Double(max(bw * bh, 1))
                // Reject thin wall panel seams, painted wall faces, and sparse texture speckles
                guard aspect <= 4.2, fillRatio >= 0.28 else { continue }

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
            guard wNorm >= 0.012, hNorm >= 0.012, wNorm <= 0.25, hNorm <= 0.25 else { continue }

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

            let rawContour = extractHoldContour(
                pixels: blob.pixels,
                cxPx: cxPx,
                cyPx: cyPx,
                width: targetW,
                height: targetH
            )
            let smooth = chaikinSmoothClosed(rawContour, iterations: 1)
            let contour = expandContourUniformPixels(
                smooth,
                centerPx: CGPoint(x: cxPx, y: cyPx),
                marginPx: 2.0,
                width: Double(targetW),
                height: Double(targetH)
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

    /// Scans the ENTIRE wall photo using ONLY a real trained neural network (Crux-style pre-cut masks):
    /// Priority:
    /// 1. Bundled Core ML YOLO-Seg (`HoldDetector.mlpackage` / `HoldSeg.mlpackage`) — 100% offline & free forever,
    /// 2. Roboflow Hosted Instance Segmentation API (`outline.roboflow.com`) — free tier over Wi-Fi,
    /// 3. Custom `/api/scan-wall` backend (Modal / local YOLOv11-Seg + SAM 2 server).
    /// Returns all detected holds with `inActiveRoute = false` so they sit invisibly on top of the photo until tapped!
    static func scanWallAIOnly(
        in image: UIImage,
        remoteEndpoint: String? = UserDefaults.standard.string(forKey: "scanWallEndpoint")
    ) async -> (holds: [ScannedHold], engine: AIVisionEngine, modelName: String?, errorMessage: String?) {
        let upright = image.normalizedUpImage()

        // 1. On-Device Core ML (zero latency, offline, free forever)
        if let mlHolds = OnDeviceHoldDetector.detectHolds(in: upright), !mlHolds.isEmpty {
            let masked = mlHolds.map { h -> ScannedHold in
                var copy = h
                copy.inActiveRoute = false
                copy.role = nil
                return copy
            }
            return (masked, .coreML, "Core ML", nil)
        }

        // 2. Roboflow Hosted Instance Segmentation API (Keychain / env key over Wi-Fi)
        if RoboflowHoldScanner.isConfigured {
            let rf = await RoboflowHoldScanner.detectHolds(in: upright)
            return (rf.holds, .roboflow, RoboflowHoldScanner.storedModelId, rf.errorMessage)
        }

        // 3. Custom Vision Server (vision-backend running Roboflow climbing-hold-detection-7uehq/22 or YOLOv11-Seg)
        if let url = resolvedEndpointURL(base: remoteEndpoint, path: "/api/scan-wall") {
            if let api = await detectViaAPIWithMeta(image: upright, url: url), !api.holds.isEmpty {
                let masked = api.holds.map { h -> ScannedHold in
                    var copy = h
                    if !copy.id.hasPrefix("ai-") { copy.id = "ai-\(copy.id)" }
                    copy.inActiveRoute = false
                    copy.role = nil
                    return copy
                }
                let warn: String? = api.modelName.lowercased().contains("opencv")
                    ? "Server ran OpenCV fallback! Restart uvicorn with ROBOFLOW_API_KEY set for full AI accuracy."
                    : nil
                return (masked, .customServer, api.modelName, warn)
            }
            return ([], .customServer, nil, "Could not reach your Vision Server at \(url.host ?? "endpoint").")
        }

        return ([], .none, nil, nil)
    }

    /// Scans the ENTIRE wall photo once to produce clean, volume/wall-panel-filtered candidate holds,
    /// each pre-enriched with its eroded-interior, chalk-resistant median CIELAB `HoldColorSignature`.
    /// Priority: Bundled Core ML YOLO-Seg -> Roboflow Cloud AI -> Custom `/api/scan-wall` -> Enhanced offline candidate detector.
    static func detectWholeWallCandidates(
        in image: UIImage,
        remoteEndpoint: String? = UserDefaults.standard.string(forKey: "scanWallEndpoint"),
        allowCloudAI: Bool = true
    ) async -> [WallHoldCandidate] {
        let upright = image.normalizedUpImage()
        var rawHolds: [ScannedHold] = []

        if let mlHolds = OnDeviceHoldDetector.detectHolds(in: upright), !mlHolds.isEmpty {
            rawHolds = mlHolds
        } else if allowCloudAI, RoboflowHoldScanner.isConfigured {
            let rf = await RoboflowHoldScanner.detectHolds(in: upright)
            if !rf.holds.isEmpty { rawHolds = rf.holds }
        }

        if rawHolds.isEmpty {
            if allowCloudAI,
               let url = resolvedEndpointURL(base: remoteEndpoint, path: "/api/scan-wall"),
               let apiHolds = await detectViaAPI(image: upright, url: url),
               !apiHolds.isEmpty {
                rawHolds = apiHolds
            } else {
                rawHolds = await Task.detached(priority: .userInitiated) {
                    detectHoldBlobsLocally(in: upright)
                }.value
            }
        }

        // Filter out oversized wall panels/volumes before computing color signatures
        let filtered = rawHolds.filter { h in
            h.w <= 0.26 && h.h <= 0.26 && (h.w * h.h) <= 0.045
        }
        return await Task.detached(priority: .userInitiated) {
            buildCandidatesWithSignatures(holds: filtered, in: upright)
        }.value
    }

    /// Computes eroded-interior median CIELAB signatures for a batch of holds in one fast RGBA pass.
    static func buildCandidatesWithSignatures(
        holds: [ScannedHold],
        in image: UIImage
    ) -> [WallHoldCandidate] {
        let upright = image.normalizedUpImage()
        guard !holds.isEmpty, let cg = upright.cgImage else { return [] }
        let targetW = min(max(cg.width, 160), 512)
        let targetH = max(160, Int((Double(cg.height) / Double(max(cg.width, 1)) * Double(targetW)).rounded()))
        let bytesPerRow = targetW * 4
        var rgba = [UInt8](repeating: 0, count: targetH * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba, width: targetW, height: targetH,
            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        return holds.map { h in
            let interior = HoldColorMatcher.sampleErodedInteriorPixels(
                for: h, rgba: rgba, width: targetW, height: targetH, bytesPerRow: bytesPerRow
            )
            let sig = HoldColorMatcher.extractSignature(from: interior)
            return WallHoldCandidate(id: h.id, hold: h, signature: sig)
        }
    }

    /// Converts a raw hold pixel mask into a clean, lightweight vector polygon using:
    /// 1. Moore-Neighbor 8-connected boundary contour tracing (equivalent to `cv2.findContours`),
    /// 2. Ramer-Douglas-Peucker polygon simplification (equivalent to `cv2.approxPolyDP`),
    /// preserving concave, L-shaped, crescent, and irregular climbing holds & volumes without thousands of points.
    static func extractHoldContour(
        pixels: [(x: Int, y: Int)],
        cxPx: Double,
        cyPx: Double,
        width: Int,
        height: Int,
        sectors: Int = 18
    ) -> [NormPoint] {
        guard pixels.count >= 6 else { return [] }

        // 1. Trace true outer boundary via Moore-Neighbor tracing
        let traced = traceMaskContour(pixels: pixels)
        if traced.count >= 4 {
            // Compute perimeter to pick an adaptive Douglas-Peucker tolerance (like cv2.approxPolyDP)
            var perimeter = 0.0
            for i in 0..<traced.count {
                let a = traced[i]
                let b = traced[(i + 1) % traced.count]
                perimeter += hypot(b.x - a.x, b.y - a.y)
            }
            let epsilon = max(1.05, perimeter * 0.014)
            var simplified = douglasPeuckerClosed(traced, epsilon: epsilon)

            // Cap vertex count to keep polygons lightweight (max ~24 vertices) while keeping >= 6 points
            if simplified.count > 24 {
                simplified = douglasPeuckerClosed(traced, epsilon: max(1.6, perimeter * 0.024))
            }
            if simplified.count < 6 && traced.count >= 6 {
                // Keep enough vertices for smooth quadratic curve rendering on simple rectangles/chips
                let step = max(1, traced.count / 12)
                simplified = stride(from: 0, to: traced.count, by: step).map { traced[$0] }
            }

            if simplified.count >= 4 {
                return simplified.map { pt in
                    NormPoint(
                        x: min(max(pt.x / Double(width), 0), 1),
                        y: min(max(pt.y / Double(height), 0), 1)
                    )
                }
            }
        }

        // Fallback: radial angular sectors if blob is ultra-small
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

    /// Moore-Neighbor 8-connected boundary tracer over a blob's binary pixel mask.
    static func traceMaskContour(pixels: [(x: Int, y: Int)]) -> [CGPoint] {
        guard !pixels.isEmpty else { return [] }
        var minX = pixels[0].x, maxX = pixels[0].x
        var minY = pixels[0].y, maxY = pixels[0].y
        for p in pixels {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        let gw = maxX - minX + 3
        let gh = maxY - minY + 3
        var grid = [Bool](repeating: false, count: gw * gh)
        for p in pixels {
            grid[(p.y - minY + 1) * gw + (p.x - minX + 1)] = true
        }

        // Find top-most, left-most foreground pixel
        var startX = -1, startY = -1
        outer: for y in 1..<(gh - 1) {
            for x in 1..<(gw - 1) {
                if grid[y * gw + x] {
                    startX = x; startY = y
                    break outer
                }
            }
        }
        guard startX >= 0 else { return [] }

        // Clockwise 8-neighbor offsets starting from West (index 0)
        let dx = [-1, -1, 0, 1, 1, 1, 0, -1]
        let dy = [0, -1, -1, -1, 0, 1, 1, 1]

        var curX = startX, curY = startY
        var enterDir = 0 // came from West (empty padding)
        var boundary: [CGPoint] = [CGPoint(x: Double(curX - 1 + minX), y: Double(curY - 1 + minY))]
        let maxSteps = pixels.count * 4 + 32

        for _ in 0..<maxSteps {
            var foundNext = false
            for offset in 0..<8 {
                let dir = (enterDir + offset) % 8
                let nx = curX + dx[dir]
                let ny = curY + dy[dir]
                if grid[ny * gw + nx] {
                    curX = nx
                    curY = ny
                    // Backtrack direction is opposite of step, then step clockwise +1
                    enterDir = (dir + 5) % 8
                    foundNext = true
                    break
                }
            }
            if !foundNext { break }
            if curX == startX && curY == startY && boundary.count > 2 { break }
            boundary.append(CGPoint(x: Double(curX - 1 + minX), y: Double(curY - 1 + minY)))
        }

        return boundary
    }

    /// Closed-polygon Ramer-Douglas-Peucker simplification (equivalent to OpenCV `cv2.approxPolyDP`).
    static func douglasPeuckerClosed(_ points: [CGPoint], epsilon: Double) -> [CGPoint] {
        guard points.count > 4 else { return points }
        // Split closed ring at the two farthest vertices so seam artifacts never occur
        let p0 = points[0]
        var splitIdx = points.count / 2
        var maxDist = -1.0
        for i in 1..<points.count {
            let d = hypot(points[i].x - p0.x, points[i].y - p0.y)
            if d > maxDist {
                maxDist = d
                splitIdx = i
            }
        }
        let firstHalf = Array(points[0...splitIdx])
        let secondHalf = Array(points[splitIdx...]) + [points[0]]
        let s1 = douglasPeuckerOpen(firstHalf, epsilon: epsilon)
        let s2 = douglasPeuckerOpen(secondHalf, epsilon: epsilon)
        // Stitch without duplicating endpoints
        return Array(s1.dropLast()) + Array(s2.dropLast())
    }

    static func douglasPeuckerOpen(_ points: [CGPoint], epsilon: Double) -> [CGPoint] {
        guard points.count > 2 else { return points }
        let start = points.first!
        let end = points.last!
        var maxDist = 0.0
        var maxIdx = 0
        for i in 1..<(points.count - 1) {
            let d = perpendicularDistance(points[i], lineStart: start, lineEnd: end)
            if d > maxDist {
                maxDist = d
                maxIdx = i
            }
        }
        if maxDist > epsilon {
            let left = douglasPeuckerOpen(Array(points[0...maxIdx]), epsilon: epsilon)
            let right = douglasPeuckerOpen(Array(points[maxIdx...]), epsilon: epsilon)
            return Array(left.dropLast()) + right
        } else {
            return [start, end]
        }
    }

    private static func perpendicularDistance(_ p: CGPoint, lineStart a: CGPoint, lineEnd b: CGPoint) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq < 1e-9 { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq, 0), 1)
        let projX = a.x + t * dx
        let projY = a.y + t * dy
        return hypot(p.x - projX, p.y - projY)
    }
}
