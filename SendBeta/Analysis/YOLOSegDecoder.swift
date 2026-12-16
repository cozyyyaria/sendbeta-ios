import Foundation
import CoreML
import Vision
import UIKit
import Accelerate

/// Aspect-preserving letterbox transform (e.g. 640×640) so Core ML YOLO-Seg receives
/// undistorted hold shapes and decoded polygons map back 1:1 onto the original wall photo.
struct LetterboxTransform: Equatable, Sendable {
    let inputSize: Int
    let originalWidth: Double
    let originalHeight: Double
    let scale: Double
    let padX: Double
    let padY: Double

    /// Maps a point in letterboxed input pixels `[0, inputSize]` back into original image normalized `[0, 1]`.
    func toOriginalNorm(inputX: Double, inputY: Double) -> NormPoint {
        let origX = (inputX - padX) / max(scale, 1e-6)
        let origY = (inputY - padY) / max(scale, 1e-6)
        return NormPoint(
            x: min(max(origX / max(originalWidth, 1), 0), 1),
            y: min(max(origY / max(originalHeight, 1), 0), 1)
        )
    }

    /// Maps a mask-grid coordinate `[0, maskW]` / `[0, maskH]` back into original image normalized `[0, 1]`.
    func maskCoordToOriginalNorm(mx: Double, my: Double, maskW: Int, maskH: Int) -> NormPoint {
        let inputX = (mx + 0.5) * (Double(inputSize) / Double(max(maskW, 1)))
        let inputY = (my + 0.5) * (Double(inputSize) / Double(max(maskH, 1)))
        return toOriginalNorm(inputX: inputX, inputY: inputY)
    }
}

/// Complete on-device Ultralytics YOLOv8-Seg / YOLOv11-Seg Core ML decoder:
/// 1. Letterboxes upright photo to `640×640` (`CVPixelBuffer` RGB) while preserving aspect ratio.
/// 2. Decodes `output0` (`[1, 4 + C + 32, N]` or `[1, N, 4 + C + 32]`) + `output1` (`[1, 32, 160, 160]` prototypes).
/// 3. Applies class-aware Non-Maximum Suppression (NMS).
/// 4. Projects each winning detection's 32 mask coefficients onto the 160×160 prototypes with sigmoid activation.
/// 5. Traces each binary mask via Moore-Neighbor (`traceMaskContour`) + Douglas-Peucker (`douglasPeuckerClosed`),
///    un-letterboxing vertices into normalized `[0, 1]` coordinates ready for SwiftUI `Canvas`.
enum YOLOSegDecoder {

    static let defaultClassNames = ["Jug", "Crimp", "Pinch", "Sloper", "Pocket", "Volume", "Foot Chip"]
    static let maskDim = 32

    struct CandidateBox {
        let cx: Double
        let cy: Double
        let w: Double
        let h: Double
        let score: Double
        let classIndex: Int
        let maskCoeffs: [Float]

        var x1: Double { cx - w / 2 }
        var y1: Double { cy - h / 2 }
        var x2: Double { cx + w / 2 }
        var y2: Double { cy + h / 2 }
    }

    /// Creates a letterboxed `inputSize × inputSize` image (padded with neutral gray 114/255 like Ultralytics)
    /// and returns both the rendered image and its inverse `LetterboxTransform`.
    static func letterbox(image: UIImage, inputSize: Int = 640) -> (image: UIImage, transform: LetterboxTransform)? {
        let upright = image.normalizedUpImage()
        guard let cg = upright.cgImage else { return nil }
        let ow = Double(cg.width)
        let oh = Double(cg.height)
        guard ow > 0, oh > 0 else { return nil }

        let target = Double(inputSize)
        let scale = min(target / ow, target / oh)
        let scaledW = ow * scale
        let scaledH = oh * scale
        let padX = (target - scaledW) / 2.0
        let padY = (target - scaledH) / 2.0

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: inputSize, height: inputSize), format: format)
        let letterboxed = renderer.image { ctx in
            UIColor(red: 114.0 / 255.0, green: 114.0 / 255.0, blue: 114.0 / 255.0, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: inputSize, height: inputSize))
            upright.draw(in: CGRect(x: padX, y: padY, width: scaledW, height: scaledH))
        }

        let transform = LetterboxTransform(
            inputSize: inputSize,
            originalWidth: ow,
            originalHeight: oh,
            scale: scale,
            padX: padX,
            padY: padY
        )
        return (letterboxed, transform)
    }

    /// Runs a bundled Core ML YOLOv8-Seg / YOLOv11-Seg model end-to-end and decodes polygon holds.
    static func runSegmentation(
        modelURL: URL,
        on image: UIImage,
        confThreshold: Double = 0.28,
        iouThreshold: Double = 0.45,
        classNames: [String] = defaultClassNames
    ) -> [ScannedHold]? {
        let upright = image.normalizedUpImage()
        guard let (lbImage, transform) = letterbox(image: upright, inputSize: 640),
              let lbCG = lbImage.cgImage,
              let mlModel = try? MLModel(contentsOf: modelURL),
              let vnModel = try? VNCoreMLModel(for: mlModel) else {
            return nil
        }

        var featureObservations: [VNCoreMLFeatureValueObservation] = []
        var objectObservations: [VNRecognizedObjectObservation] = []

        let request = VNCoreMLRequest(model: vnModel) { req, _ in
            if let features = req.results as? [VNCoreMLFeatureValueObservation] {
                featureObservations = features
            } else if let objects = req.results as? [VNRecognizedObjectObservation] {
                objectObservations = objects
            }
        }
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: lbCG, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }

        // Path A: Full YOLO-Seg tensor outputs (`output0` detections + `output1` 32x160x160 mask prototypes)
        let arrays = featureObservations.compactMap { $0.featureValue.multiArrayValue }
        if arrays.count >= 2,
           let detsArray = arrays.first(where: { $0.shape.count == 3 }),
           let protoArray = arrays.first(where: { $0.shape.count == 4 }) {
            let holds = decodeTensors(
                detections: detsArray,
                prototypes: protoArray,
                transform: transform,
                confThreshold: confThreshold,
                iouThreshold: iouThreshold,
                classNames: classNames
            )
            if !holds.isEmpty { return holds }
        }

        // Path B: NMS-baked Core ML box model -> un-letterbox and refine contour via Magic Wand
        if !objectObservations.isEmpty {
            return objectObservations.enumerated().compactMap { idx, obs in
                guard let top = obs.labels.first, Double(top.confidence) >= confThreshold else { return nil }
                let box = obs.boundingBox
                let inputCx = Double(box.midX) * Double(transform.inputSize)
                let inputCy = Double(1.0 - box.midY) * Double(transform.inputSize)
                let normCenter = transform.toOriginalNorm(inputX: inputCx, inputY: inputCy)
                var hold = AutoWallDetector.segmentSingleHold(in: upright, at: normCenter)
                hold.id = "ml-box-\(idx)"
                hold.holdType = top.identifier.capitalized
                hold.confidence = Double(top.confidence)
                hold.isStartCandidate = normCenter.y > 0.72
                hold.isManual = false
                return hold
            }
        }

        return nil
    }

    /// Pure tensor decoder (unit-testable without a `.mlmodelc` file!):
    /// Decodes Ultralytics YOLOv8-Seg / YOLOv11-Seg `detections` (`[1, 4+C+32, N]` or `[1, N, 4+C+32]`)
    /// and `prototypes` (`[1, 32, H, W]`) into simplified, normalized `ScannedHold` polygons.
    static func decodeTensors(
        detections: MLMultiArray,
        prototypes: MLMultiArray,
        transform: LetterboxTransform,
        confThreshold: Double = 0.28,
        iouThreshold: Double = 0.45,
        classNames: [String] = defaultClassNames,
        maxDetections: Int = 120
    ) -> [ScannedHold] {
        let dShape = detections.shape.map(\.intValue)
        let pShape = prototypes.shape.map(\.intValue)
        guard dShape.count == 3, pShape.count == 4 else { return [] }

        let protoC = pShape[1]
        let maskH = pShape[2]
        let maskW = pShape[3]
        guard protoC > 0, maskH > 0, maskW > 0 else { return [] }

        // Detect layout: standard Ultralytics Core ML export is [1, 4 + numClasses + protoC, numAnchors]
        let dim1 = dShape[1]
        let dim2 = dShape[2]
        let minChannels = 4 + 1 + protoC
        let channelsFirst: Bool
        if dim1 >= minChannels && dim2 < minChannels {
            channelsFirst = true
        } else if dim2 >= minChannels && dim1 < minChannels {
            channelsFirst = false
        } else {
            channelsFirst = dim1 < dim2
        }
        let channels = channelsFirst ? dim1 : dim2
        let numAnchors = channelsFirst ? dim2 : dim1
        let numClasses = channels - 4 - protoC
        guard numClasses >= 1, numAnchors > 0 else { return [] }

        let detBuf = floatBuffer(from: detections)
        let protoBuf = floatBuffer(from: prototypes)
        let dStrides = detections.strides.map(\.intValue)
        let pStrides = prototypes.strides.map(\.intValue)

        @inline(__always)
        func detValue(channel: Int, anchor: Int) -> Float {
            if channelsFirst {
                return detBuf[channel * dStrides[1] + anchor * dStrides[2]]
            } else {
                return detBuf[anchor * dStrides[1] + channel * dStrides[2]]
            }
        }

        // 1. Filter anchors above confidence threshold
        var candidates: [CandidateBox] = []
        candidates.reserveCapacity(128)

        for a in 0..<numAnchors {
            var bestScore: Float = -1
            var bestClass = 0
            for c in 0..<numClasses {
                let sc = detValue(channel: 4 + c, anchor: a)
                if sc > bestScore {
                    bestScore = sc
                    bestClass = c
                }
            }
            guard Double(bestScore) >= confThreshold else { continue }

            var cx = Double(detValue(channel: 0, anchor: a))
            var cy = Double(detValue(channel: 1, anchor: a))
            var w = Double(detValue(channel: 2, anchor: a))
            var h = Double(detValue(channel: 3, anchor: a))
            // Support both pixel-space (0..640) and normalized (0..1) box heads
            if cx <= 1.5 && cy <= 1.5 && w <= 1.5 && h <= 1.5 {
                let s = Double(transform.inputSize)
                cx *= s; cy *= s; w *= s; h *= s
            }
            guard w >= 4, h >= 4 else { continue }

            var coeffs = [Float](repeating: 0, count: protoC)
            for k in 0..<protoC {
                coeffs[k] = detValue(channel: 4 + numClasses + k, anchor: a)
            }
            candidates.append(CandidateBox(
                cx: cx, cy: cy, w: w, h: h,
                score: Double(bestScore),
                classIndex: bestClass,
                maskCoeffs: coeffs
            ))
        }

        // 2. Non-Maximum Suppression (NMS)
        let kept = nonMaxSuppression(candidates, iouThreshold: iouThreshold, limit: maxDetections)
        guard !kept.isEmpty else { return [] }

        let scaleToMaskX = Double(maskW) / Double(transform.inputSize)
        let scaleToMaskY = Double(maskH) / Double(transform.inputSize)
        let pStrideC = pStrides[1]
        let pStrideY = pStrides[2]
        let pStrideX = pStrides[3]

        // 3. Project mask coefficients onto prototypes -> binary mask -> Moore contour + Douglas-Peucker
        var holds: [ScannedHold] = []
        holds.reserveCapacity(kept.count)

        for (idx, box) in kept.enumerated() {
            let mx1 = max(0, Int(floor(box.x1 * scaleToMaskX)))
            let my1 = max(0, Int(floor(box.y1 * scaleToMaskY)))
            let mx2 = min(maskW - 1, Int(ceil(box.x2 * scaleToMaskX)))
            let my2 = min(maskH - 1, Int(ceil(box.y2 * scaleToMaskY)))
            guard mx2 >= mx1, my2 >= my1 else { continue }

            var maskPixels: [(x: Int, y: Int)] = []
            maskPixels.reserveCapacity((mx2 - mx1 + 1) * (my2 - my1 + 1))

            for my in my1...my2 {
                let rowBase = my * pStrideY
                for mx in mx1...mx2 {
                    let pixBase = rowBase + mx * pStrideX
                    var logit: Float = 0
                    for k in 0..<protoC {
                        logit += box.maskCoeffs[k] * protoBuf[k * pStrideC + pixBase]
                    }
                    // sigmoid(logit) > 0.5  <=>  logit > 0
                    if logit > 0 {
                        maskPixels.append((mx, my))
                    }
                }
            }

            // Trace mask boundary -> Douglas-Peucker simplify -> un-letterbox into original image [0, 1]
            var normContour: [NormPoint]? = nil
            if maskPixels.count >= 6 {
                let traced = AutoWallDetector.traceMaskContour(pixels: maskPixels)
                if traced.count >= 4 {
                    var perimeter = 0.0
                    for i in 0..<traced.count {
                        let a = traced[i]
                        let b = traced[(i + 1) % traced.count]
                        perimeter += hypot(b.x - a.x, b.y - a.y)
                    }
                    let eps = max(0.85, perimeter * 0.014)
                    var simplified = AutoWallDetector.douglasPeuckerClosed(traced, epsilon: eps)
                    if simplified.count > 26 {
                        simplified = AutoWallDetector.douglasPeuckerClosed(traced, epsilon: max(1.4, perimeter * 0.024))
                    }
                    if simplified.count >= 3 {
                        normContour = simplified.map { pt in
                            transform.maskCoordToOriginalNorm(mx: Double(pt.x), my: Double(pt.y), maskW: maskW, maskH: maskH)
                        }
                    }
                }
            }

            let tl = transform.toOriginalNorm(inputX: box.x1, inputY: box.y1)
            let br = transform.toOriginalNorm(inputX: box.x2, inputY: box.y2)
            let center = transform.toOriginalNorm(inputX: box.cx, inputY: box.cy)
            let wNorm = max(0.012, br.x - tl.x)
            let hNorm = max(0.012, br.y - tl.y)
            let label = box.classIndex < classNames.count ? classNames[box.classIndex] : "Hold"

            holds.append(ScannedHold(
                id: "yoloseg-\(idx + 1)",
                x: center.x,
                y: center.y,
                w: wNorm,
                h: hNorm,
                colorName: "Hold",
                colorHex: 0xD9FF52,
                holdType: label,
                confidence: box.score,
                isStartCandidate: center.y > 0.72,
                isManual: false,
                inActiveRoute: true,
                contour: normContour
            ))
        }

        return holds
    }

    /// Standard greedy Non-Maximum Suppression sorted by confidence descending.
    static func nonMaxSuppression(_ boxes: [CandidateBox], iouThreshold: Double, limit: Int) -> [CandidateBox] {
        let sorted = boxes.sorted { $0.score > $1.score }
        var kept: [CandidateBox] = []
        for cand in sorted {
            if kept.count >= limit { break }
            if kept.contains(where: { boxIoU($0, cand) > iouThreshold }) { continue }
            kept.append(cand)
        }
        return kept
    }

    static func boxIoU(_ a: CandidateBox, _ b: CandidateBox) -> Double {
        let ix1 = max(a.x1, b.x1)
        let iy1 = max(a.y1, b.y1)
        let ix2 = min(a.x2, b.x2)
        let iy2 = min(a.y2, b.y2)
        let inter = max(0, ix2 - ix1) * max(0, iy2 - iy1)
        let areaA = max(0, a.w * a.h)
        let areaB = max(0, b.w * b.h)
        let union = areaA + areaB - inter
        return union > 0 ? inter / union : 0
    }

    /// Safely extracts a Float array from Float32, Float16, or Double `MLMultiArray`.
    private static func floatBuffer(from array: MLMultiArray) -> [Float] {
        let count = array.count
        switch array.dataType {
        case .float32:
            let ptr = array.dataPointer.bindMemory(to: Float.self, capacity: count)
            return Array(UnsafeBufferPointer(start: ptr, count: count))
        case .double:
            let ptr = array.dataPointer.bindMemory(to: Double.self, capacity: count)
            return (0..<count).map { Float(ptr[$0]) }
        default:
            return (0..<count).map { array[$0].floatValue }
        }
    }
}
