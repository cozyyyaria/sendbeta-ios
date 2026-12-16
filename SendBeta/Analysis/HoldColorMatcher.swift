import UIKit

/// Chalk-resistant median CIELAB color signature extracted from a hold's eroded interior pixels.
struct HoldColorSignature: Equatable, Hashable, Sendable {
    let l: Double
    let a: Double
    let b: Double
    let isNeutral: Bool
    let sampleCount: Int

    var chroma: Double { hypot(a, b) }
}

/// Candidate hold detected across the whole wall photo, pre-enriched with its eroded-interior
/// `HoldColorSignature` so live sensitivity slider updates (`12 strict ↔ 28 loose`) run in <1ms.
struct WallHoldCandidate: Identifiable, Sendable {
    let id: String
    let hold: ScannedHold
    let signature: HoldColorSignature
}

/// Chalk-resistant CIELAB hold color matcher & spatial route coherency filter:
/// 1. Samples ONLY the eroded interior (~15–20% inset from outer rim) of a hold polygon/ellipse so wall
///    background and dark drop-shadows around the rim never pollute the hold's color signature.
/// 2. Masks out white chalk & spotlight glare (`S < 0.22 && V > 0.65`) and deep bolt-hole shadows (`V < 0.16`),
///    falling back to median luminance when <15% chromatic pixels remain (white/black/heavily chalked holds).
/// 3. Compares holds with `wL = 0.25` for colorful holds (so shadowed & spotlight yellow holds match cleanly)
///    and `wL = 1.0` for neutral holds (`chroma < 14`), never matching bright colored holds with neutral black/grey holds.
/// 4. Enforces climbing spatial coherency from seed holds so stray far-off same-color holds on unrelated walls
///    are filtered out while keeping reachable route progression intact.
enum HoldColorMatcher {

    /// Raw RGB pixel (`0.0...1.0` per channel) for direct signature extraction and unit testing.
    struct RGBPixel: Sendable {
        let r: Double
        let g: Double
        let b: Double
    }

    /// Extracts a chalk-filtered median CIELAB signature from interior RGB pixels of a hold mask.
    static func extractSignature(from interiorPixels: [RGBPixel]) -> HoldColorSignature {
        guard !interiorPixels.isEmpty else {
            return HoldColorSignature(l: 50, a: 0, b: 0, isNeutral: true, sampleCount: 0)
        }

        var validL: [Double] = []
        var validA: [Double] = []
        var validB: [Double] = []
        validL.reserveCapacity(interiorPixels.count)
        validA.reserveCapacity(interiorPixels.count)
        validB.reserveCapacity(interiorPixels.count)

        var fallbackL: [Double] = []
        var fallbackA: [Double] = []
        var fallbackB: [Double] = []
        fallbackL.reserveCapacity(interiorPixels.count)
        fallbackA.reserveCapacity(interiorPixels.count)
        fallbackB.reserveCapacity(interiorPixels.count)

        for px in interiorPixels {
            let maxC = max(px.r, px.g, px.b)
            let minC = min(px.r, px.g, px.b)
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            let value = maxC

            let lab = HoldColorClusterer.rgbToLab(r: px.r, g: px.g, b: px.b)
            fallbackL.append(lab.l)
            fallbackA.append(lab.a)
            fallbackB.append(lab.b)

            // Skip white chalk/glare (low saturation, high brightness) and bolt-hole shadows
            let isChalkOrGlare = sat < 0.22 && value > 0.65
            let isDeepShadow = value < 0.16

            if !isChalkOrGlare && !isDeepShadow {
                validL.append(lab.l)
                validA.append(lab.a)
                validB.append(lab.b)
            }
        }

        // If the hold itself is white, black, or >85% covered in chalk, use all interior pixels
        let useChromatic = Double(validL.count) >= Double(interiorPixels.count) * 0.15
        let lMed = median(useChromatic ? validL : fallbackL)
        let aMed = median(useChromatic ? validA : fallbackA)
        let bMed = median(useChromatic ? validB : fallbackB)
        let chroma = hypot(aMed, bMed)

        return HoldColorSignature(
            l: lMed,
            a: aMed,
            b: bMed,
            isNeutral: chroma < 14.0,
            sampleCount: useChromatic ? validL.count : fallbackL.count
        )
    }

    /// Computes weighted CIELAB route-color distance between seed and candidate hold signatures.
    /// Returns `.infinity` if one is colorful and the other is neutral (black/white/grey).
    static func routeColorDistance(seed: HoldColorSignature, candidate: HoldColorSignature) -> Double {
        if seed.isNeutral != candidate.isNeutral {
            return .infinity
        }
        let weightL = seed.isNeutral ? 1.0 : 0.25
        let dL = seed.l - candidate.l
        let dA = seed.a - candidate.a
        let dB = seed.b - candidate.b
        return sqrt(weightL * dL * dL + dA * dA + dB * dB)
    }

    /// Returns true if `candidate` matches `seed`'s route color within `threshold` (typical: 12 strict ↔ 28 loose, default 20).
    static func isSameRouteColor(
        seed: HoldColorSignature,
        candidate: HoldColorSignature,
        threshold: Double = 20.0
    ) -> Bool {
        routeColorDistance(seed: seed, candidate: candidate) <= threshold
    }

    /// Extracts eroded interior RGB pixels (~18% inset from hold boundary) for a `ScannedHold` from an RGBA buffer.
    static func sampleErodedInteriorPixels(
        for hold: ScannedHold,
        rgba: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int,
        insetFraction: Double = 0.18
    ) -> [RGBPixel] {
        guard width > 0, height > 0 else { return [] }
        let cx = hold.x * Double(width)
        let cy = hold.y * Double(height)
        let rx = max(2.5, hold.w * Double(width) * 0.5)
        let ry = max(2.5, hold.h * Double(height) * 0.5)

        // Inset polygon vertices inward toward centroid by ~18% so we never sample wall border or drop-shadow rim
        let scale = max(0.55, 1.0 - insetFraction)
        let erodedPoly: [(x: Double, y: Double)]? = hold.contour.flatMap { pts in
            guard pts.count >= 3 else { return nil }
            return pts.map { p in
                let px = p.x * Double(width)
                let py = p.y * Double(height)
                return (cx + (px - cx) * scale, cy + (py - cy) * scale)
            }
        }

        let x0 = max(0, Int((cx - rx * scale).rounded(.down)))
        let x1 = min(width - 1, Int((cx + rx * scale).rounded(.up)))
        let y0 = max(0, Int((cy - ry * scale).rounded(.down)))
        let y1 = min(height - 1, Int((cy + ry * scale).rounded(.up)))
        guard x0 <= x1, y0 <= y1 else { return [] }

        let stepX = max(1, (x1 - x0) / 14)
        let stepY = max(1, (y1 - y0) / 14)
        var pixels: [RGBPixel] = []
        pixels.reserveCapacity(196)

        for y in stride(from: y0, through: y1, by: stepY) {
            for x in stride(from: x0, through: x1, by: stepX) {
                let inside: Bool
                if let poly = erodedPoly {
                    inside = pointInPolygon(x: Double(x), y: Double(y), poly: poly)
                } else {
                    let nx = (Double(x) - cx) / max(rx * scale, 1.0)
                    let ny = (Double(y) - cy) / max(ry * scale, 1.0)
                    inside = (nx * nx + ny * ny) <= 1.0
                }
                guard inside else { continue }
                let off = y * bytesPerRow + x * 4
                pixels.append(RGBPixel(
                    r: Double(rgba[off]) / 255.0,
                    g: Double(rgba[off + 1]) / 255.0,
                    b: Double(rgba[off + 2]) / 255.0
                ))
            }
        }

        // Tiny foot-chip fallback: always grab at least a 3×3 core around center
        if pixels.count < 5 {
            let ix = min(max(Int(cx.rounded()), 0), width - 1)
            let iy = min(max(Int(cy.rounded()), 0), height - 1)
            for dy in -1...1 {
                for dx in -1...1 {
                    let nx = ix + dx, ny = iy + dy
                    guard nx >= 0, nx < width, ny >= 0, ny < height else { continue }
                    let off = ny * bytesPerRow + nx * 4
                    pixels.append(RGBPixel(
                        r: Double(rgba[off]) / 255.0,
                        g: Double(rgba[off + 1]) / 255.0,
                        b: Double(rgba[off + 2]) / 255.0
                    ))
                }
            }
        }
        return pixels
    }

    /// Convenience: extracts `HoldColorSignature` for a single hold directly from a `UIImage`.
    static func extractSignature(for hold: ScannedHold, in image: UIImage) -> HoldColorSignature {
        let upright = image.normalizedUpImage()
        guard let cg = upright.cgImage else {
            return HoldColorSignature(l: 50, a: 0, b: 0, isNeutral: true, sampleCount: 0)
        }
        let targetW = min(max(cg.width, 160), 512)
        let targetH = max(160, Int((Double(cg.height) / Double(max(cg.width, 1)) * Double(targetW)).rounded()))
        let bytesPerRow = targetW * 4
        var rgba = [UInt8](repeating: 0, count: targetH * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba, width: targetW, height: targetH,
            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return HoldColorSignature(l: 50, a: 0, b: 0, isNeutral: true, sampleCount: 0)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        let pixels = sampleErodedInteriorPixels(for: hold, rgba: rgba, width: targetW, height: targetH, bytesPerRow: bytesPerRow)
        return extractSignature(from: pixels)
    }

    /// Filters whole-wall candidates by:
    /// 1. Chalk-resistant CIELAB route color match against any seed hold (`threshold`: 12 strict ↔ 28 loose),
    /// 2. Spatial climbing progression coherency (reachable chain expansion from seed holds so unrelated
    ///    same-color boulders across the gym aren't accidentally pulled in).
    static func matchRouteCandidates(
        seeds: [(hold: ScannedHold, signature: HoldColorSignature)],
        candidates: [WallHoldCandidate],
        colorThreshold: Double = 20.0,
        enforceSpatialCoherency: Bool = true,
        maxStepReachNorm: Double = 0.28
    ) -> [ScannedHold] {
        guard !seeds.isEmpty else { return [] }

        // 1. Color filter against all seed signatures (also rejects oversized wall panels/volumes)
        let colorMatched = candidates.filter { cand in
            // Reject oversized wall faces/volumes (> 4.5% of image area or > 26% span)
            guard cand.hold.w <= 0.26, cand.hold.h <= 0.26, (cand.hold.w * cand.hold.h) <= 0.045 else {
                return false
            }
            return seeds.contains { seed in
                isSameRouteColor(seed: seed.signature, candidate: cand.signature, threshold: colorThreshold)
            }
        }

        guard enforceSpatialCoherency, !colorMatched.isEmpty else {
            return colorMatched.map(\.hold)
        }

        // 2. Plausible climbing progression (BFS reachability chain from tapped seed holds):
        //    Each newly accepted hold can reach the next hold within `maxStepReachNorm` (weighted slightly
        //    tighter horizontally than vertically since boulder lines climb upward along a wall corridor).
        var accepted: [ScannedHold] = []
        var frontier: [NormPoint] = seeds.map { NormPoint(x: $0.hold.x, y: $0.hold.y) }
        var remaining = colorMatched

        var grew = true
        while grew {
            grew = false
            var nextRemaining: [WallHoldCandidate] = []
            for cand in remaining {
                let cx = cand.hold.x, cy = cand.hold.y
                let reachable = frontier.contains { pt in
                    let dx = (cx - pt.x) * 1.15 // mild corridor preference along route line
                    let dy = (cy - pt.y) * 0.90 // vertical climbing reach slightly longer
                    return hypot(dx, dy) <= maxStepReachNorm
                }
                if reachable {
                    var h = cand.hold
                    h.inActiveRoute = true
                    accepted.append(h)
                    frontier.append(NormPoint(x: cx, y: cy))
                    grew = true
                } else {
                    nextRemaining.append(cand)
                }
            }
            remaining = nextRemaining
        }

        return accepted
    }

    // MARK: - Helpers

    private static func pointInPolygon(x: Double, y: Double, poly: [(x: Double, y: Double)]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let xi = poly[i].x, yi = poly[i].y
            let xj = poly[j].x, yj = poly[j].y
            let intersects = ((yi > y) != (yj > y))
                && (x < (xj - xi) * (y - yi) / ((yj - yi) == 0 ? 1e-9 : (yj - yi)) + xi)
            if intersects { inside.toggle() }
            j = i
        }
        return inside
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }
}
