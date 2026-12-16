import XCTest
import CoreML
import UIKit
@testable import SendBeta

final class V5VisionPipelineTests: XCTestCase {

    func testLetterboxPreservesAspectRatioAndInverseMapsCoordinates() throws {
        // Portrait 600x1200 image -> letterboxed to 640x640 (scale 640/1200, padX = 160, padY = 0)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 1200))
        let portrait = renderer.image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 1200))
        }

        let result = try XCTUnwrap(YOLOSegDecoder.letterbox(image: portrait, inputSize: 640))
        XCTAssertEqual(result.transform.padX, 160.0, accuracy: 0.5)
        XCTAssertEqual(result.transform.padY, 0.0, accuracy: 0.5)

        // Center of 640x640 input -> (0.5, 0.5) in original portrait photo
        let center = result.transform.toOriginalNorm(inputX: 320, inputY: 320)
        XCTAssertEqual(center.x, 0.5, accuracy: 1e-3)
        XCTAssertEqual(center.y, 0.5, accuracy: 1e-3)

        // Left edge of actual image content (inputX = 160) -> x = 0.0
        let leftEdge = result.transform.toOriginalNorm(inputX: 160, inputY: 320)
        XCTAssertEqual(leftEdge.x, 0.0, accuracy: 1e-3)
    }

    func testYOLOSegDecoderExtractsNeuralMaskPolygonsAndAppliesNMS() throws {
        // Synthetic Ultralytics YOLOv11-Seg outputs:
        // output0: [1, 4 + 3 classes + 32 mask coeffs = 39, 3 anchors]
        // output1: [1, 32, 160, 160] mask prototypes
        let numClasses = 3
        let protoC = 32
        let channels = 4 + numClasses + protoC
        let numAnchors = 3

        let dets = try MLMultiArray(shape: [1, NSNumber(value: channels), NSNumber(value: numAnchors)], dataType: .float32)
        let protos = try MLMultiArray(shape: [1, NSNumber(value: protoC), 160, 160], dataType: .float32)

        // Zero-initialize
        for i in 0..<dets.count { dets[i] = 0 }
        for i in 0..<protos.count { protos[i] = -2.0 } // negative background logits

        // Prototype channel 0 activates a real circular hold mask centered at (80, 80) radius 14 in 160x160 grid
        let pStrides = protos.strides.map(\.intValue)
        for y in 0..<160 {
            for x in 0..<160 {
                let d = hypot(Double(x - 80), Double(y - 80))
                let val: Float = d <= 14.0 ? 4.0 : -4.0
                protos[0 * pStrides[1] + y * pStrides[2] + x * pStrides[3]] = NSNumber(value: val)
            }
        }

        let dStrides = dets.strides.map(\.intValue)
        func setDet(ch: Int, anchor: Int, val: Float) {
            dets[ch * dStrides[1] + anchor * dStrides[2]] = NSNumber(value: val)
        }

        // Anchor 0: strong detection centered at (320, 320), 120x120 box, class 1 ("Crimp"), score 0.92, coeff[0] = 1.0
        setDet(ch: 0, anchor: 0, val: 320)
        setDet(ch: 1, anchor: 0, val: 320)
        setDet(ch: 2, anchor: 0, val: 120)
        setDet(ch: 3, anchor: 0, val: 120)
        setDet(ch: 4 + 1, anchor: 0, val: 0.92)
        setDet(ch: 4 + numClasses + 0, anchor: 0, val: 1.0)

        // Anchor 1: overlapping duplicate box with lower score 0.70 (must be suppressed by NMS!)
        setDet(ch: 0, anchor: 1, val: 322)
        setDet(ch: 1, anchor: 1, val: 319)
        setDet(ch: 2, anchor: 1, val: 118)
        setDet(ch: 3, anchor: 1, val: 122)
        setDet(ch: 4 + 1, anchor: 1, val: 0.70)
        setDet(ch: 4 + numClasses + 0, anchor: 1, val: 1.0)

        // Anchor 2: low confidence noise 0.10 (filtered out by confThreshold)
        setDet(ch: 0, anchor: 2, val: 100)
        setDet(ch: 1, anchor: 2, val: 100)
        setDet(ch: 2, anchor: 2, val: 40)
        setDet(ch: 3, anchor: 2, val: 40)
        setDet(ch: 4 + 0, anchor: 2, val: 0.10)

        let transform = LetterboxTransform(inputSize: 640, originalWidth: 640, originalHeight: 640, scale: 1.0, padX: 0, padY: 0)
        let holds = YOLOSegDecoder.decodeTensors(
            detections: dets,
            prototypes: protos,
            transform: transform,
            confThreshold: 0.30,
            iouThreshold: 0.45,
            classNames: ["Jug", "Crimp", "Volume"]
        )

        XCTAssertEqual(holds.count, 1)
        let hold = try XCTUnwrap(holds.first)
        XCTAssertEqual(hold.holdType, "Crimp")
        XCTAssertEqual(hold.x, 0.5, accuracy: 0.02)
        XCTAssertEqual(hold.y, 0.5, accuracy: 0.02)
        let contour = try XCTUnwrap(hold.contour)
        XCTAssertGreaterThanOrEqual(contour.count, 4)
        XCTAssertLessThanOrEqual(contour.count, 26)
        XCTAssertTrue(contour.allSatisfy { $0.x >= 0 && $0.x <= 1 && $0.y >= 0 && $0.y <= 1 })
    }

    func testRemoteEndpointResolutionAndPolygonJSONParsing() throws {
        XCTAssertEqual(
            AutoWallDetector.resolvedEndpointURL(base: "192.168.1.5:8000/", path: "/api/scan-wall")?.absoluteString,
            "http://192.168.1.5:8000/api/scan-wall"
        )
        XCTAssertEqual(
            AutoWallDetector.resolvedEndpointURL(base: "https://vision.sendbeta.app/api/scan-wall", path: "/api/magic-wand")?.absoluteString,
            "https://vision.sendbeta.app/api/magic-wand"
        )

        // Compact [[x, y]] format returned by FastAPI OpenCV/YOLO-Seg backend
        let payload: [String: Any] = [
            "id": "yolo-1",
            "x": 0.42,
            "y": 0.65,
            "w": 0.09,
            "h": 0.08,
            "colorName": "Pink",
            "colorHex": 0xFF4F9A,
            "holdType": "Jug",
            "confidence": 0.94,
            "contour": [[0.38, 0.61], [0.46, 0.61], [0.47, 0.69], [0.37, 0.68]],
        ]
        let hold = AutoWallDetector.parseRemoteHold(payload, index: 0, defaultRole: .start)
        XCTAssertEqual(hold.role, .start)
        XCTAssertEqual(hold.colorHex, 0xFF4F9A)
        XCTAssertEqual(hold.contour?.count, 4)
        XCTAssertEqual(hold.contour?.first?.x ?? 0, 0.38, accuracy: 1e-6)
    }

    func testChromaWeightedDeltaEUnifies3DShadedFacetsAndRejectsWall() {
        let litYellow = HoldColorClusterer.rgbToLab(r: 0.96, g: 0.84, b: 0.14)
        let shadedYellow = HoldColorClusterer.rgbToLab(r: 0.66, g: 0.56, b: 0.08)
        let grayWall = HoldColorClusterer.rgbToLab(r: 0.52, g: 0.52, b: 0.50)

        let facetDist = AutoWallDetector.chromaWeightedDeltaE(litYellow, shadedYellow)
        let wallDist = AutoWallDetector.chromaWeightedDeltaE(litYellow, grayWall)
        XCTAssertLessThan(facetDist, 20.0)
        XCTAssertGreaterThan(wallDist, 45.0)
    }

    func testMagicWandOutlinesTwoTonePyramidVolumeAndExpandsRim() throws {
        // Synthetic gym wall with a 2-tone shadowed yellow pyramid volume (bright left face + shadowed right face)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 500, height: 600))
        let wall = renderer.image { ctx in
            UIColor(red: 0.54, green: 0.53, blue: 0.51, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 500, height: 600))

            // Lit face of yellow pyramid
            UIColor(red: 0.96, green: 0.84, blue: 0.14, alpha: 1).setFill()
            ctx.fill(CGRect(x: 200, y: 210, width: 42, height: 70))
            // Shaded face of same yellow pyramid
            UIColor(red: 0.70, green: 0.59, blue: 0.09, alpha: 1).setFill()
            ctx.fill(CGRect(x: 242, y: 210, width: 38, height: 70))
        }

        let hold = AutoWallDetector.segmentSingleHold(in: wall, at: NormPoint(x: 220.0 / 500.0, y: 245.0 / 600.0), role: .hand)
        let contour = try XCTUnwrap(hold.contour)
        XCTAssertGreaterThanOrEqual(contour.count, 4)
        // Should capture BOTH the lit and shaded faces (total width ~80/500 = 0.16)
        XCTAssertGreaterThan(hold.w, 0.11)
        // Must stay compact and never bleed wildly across the wall
        XCTAssertLessThan(hold.w, 0.24)
    }

    func testMagicWandDoesNotLeakOntoSameColorPaintedWallOrAdjacentBlackHold() throws {
        // Recreates the exact tricky gym scenarios from the user's photo:
        // 1. Bright yellow hold bolted onto a darker orange-yellow painted wall panel (with contact shadow rim)
        // 2. Pale chalky yellow hold right next to a dark black hold on a grey wall
        // 3. Tiny circular foot chip on a 9:16 portrait wall (must stay compact & circular, never giant vertical oval!)
        let W: CGFloat = 540
        let H: CGFloat = 960
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: W, height: H))
        let wall = renderer.image { ctx in
            // Right half: grey textured climbing wall
            UIColor(red: 0.48, green: 0.47, blue: 0.45, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

            // Left half: darker brownish-orange/yellow painted panel (just like the user's wall)
            UIColor(red: 0.52, green: 0.36, blue: 0.10, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: W * 0.48, height: H))

            // Hold 1: Bright yellow oval hold sitting ON the yellow-orange wall panel with contact shadow
            UIColor(red: 0.24, green: 0.16, blue: 0.05, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 118, y: 398, width: 48, height: 42))
            UIColor(red: 0.94, green: 0.82, blue: 0.24, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 120, y: 396, width: 42, height: 36))

            // Hold 2: Pale chalky yellow hold right next to a huge black jug on grey wall
            UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 332, y: 455, width: 80, height: 55))
            UIColor(red: 0.86, green: 0.83, blue: 0.65, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 292, y: 468, width: 34, height: 40))

            // Hold 3: Tiny round foot chip on grey wall (22x22 px)
            UIColor(red: 0.88, green: 0.78, blue: 0.26, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 410, y: 520, width: 24, height: 24))
        }

        // 1. Yellow hold on yellow-orange wall must NOT leak down/across the wall!
        let holdOnYellowWall = AutoWallDetector.segmentSingleHold(
            in: wall,
            at: NormPoint(x: 141.0 / Double(W), y: 414.0 / Double(H)),
            role: .hand
        )
        XCTAssertLessThan(holdOnYellowWall.w, 0.14)
        XCTAssertLessThan(holdOnYellowWall.h, 0.09)
        XCTAssertEqual(holdOnYellowWall.x, 141.0 / Double(W), accuracy: 0.025)
        XCTAssertEqual(holdOnYellowWall.y, 414.0 / Double(H), accuracy: 0.025)

        // 2. Pale chalky hold next to black jug must NOT jump onto the black jug!
        let paleHold = AutoWallDetector.segmentSingleHold(
            in: wall,
            at: NormPoint(x: 309.0 / Double(W), y: 488.0 / Double(H)),
            role: .hand
        )
        XCTAssertLessThan(paleHold.w, 0.12)
        XCTAssertEqual(paleHold.x, 309.0 / Double(W), accuracy: 0.025)

        // 3. Tiny foot chip on 9:16 portrait wall stays tight & nearly circular in pixels (aspect near 1.0)
        let footChip = AutoWallDetector.segmentSingleHold(
            in: wall,
            at: NormPoint(x: 422.0 / Double(W), y: 532.0 / Double(H)),
            role: .foot
        )
        let footWpx = footChip.w * Double(W)
        let footHpx = footChip.h * Double(H)
        let pxAspect = max(footWpx, footHpx) / max(min(footWpx, footHpx), 1)
        XCTAssertLessThan(footWpx, 44.0)
        XCTAssertLessThan(pxAspect, 1.45)
    }

    func testCruxFreehandLassoCircleStampAndHoldResize() throws {
        // Freehand finger loop around a hold -> smooth closed polygon
        let loop = [
            NormPoint(x: 0.40, y: 0.30), NormPoint(x: 0.45, y: 0.28),
            NormPoint(x: 0.50, y: 0.31), NormPoint(x: 0.49, y: 0.37),
            NormPoint(x: 0.43, y: 0.38), NormPoint(x: 0.39, y: 0.34),
        ]
        var drawn = try XCTUnwrap(AutoWallDetector.createFreehandHold(points: loop, role: .start))
        XCTAssertEqual(drawn.role, .start)
        XCTAssertTrue(drawn.isStartCandidate)
        XCTAssertGreaterThanOrEqual(drawn.contour?.count ?? 0, 4)

        // Scale hold larger and verify bounding box grows proportionally
        let origW = drawn.w
        drawn.scale(by: 1.25)
        XCTAssertEqual(drawn.w, origW * 1.25, accuracy: 1e-4)

        // Circle stamp creates 24-vertex true-circle polygon
        let circle = AutoWallDetector.createCircleHold(center: NormPoint(x: 0.6, y: 0.5), radiusX: 0.03, radiusY: 0.017, role: .foot)
        XCTAssertEqual(circle.contour?.count, 24)
        XCTAssertEqual(circle.role, .foot)
    }

    func testHoldColorMatcherFiltersChalkShadowsAndSeparatesNeutralFromColored() {
        // Seed: bright yellow hold with 40% white chalk dust + 15% dark bolt-hole shadows mixed in
        var chalkyYellowPixels: [HoldColorMatcher.RGBPixel] = []
        for _ in 0..<45 { chalkyYellowPixels.append(.init(r: 0.95, g: 0.84, b: 0.14)) } // yellow resin
        for _ in 0..<40 { chalkyYellowPixels.append(.init(r: 0.94, g: 0.94, b: 0.93)) } // white chalk (S<0.22, V>0.65)
        for _ in 0..<15 { chalkyYellowPixels.append(.init(r: 0.08, g: 0.07, b: 0.05)) } // bolt shadow (V<0.16)

        let seedYellow = HoldColorMatcher.extractSignature(from: chalkyYellowPixels)
        XCTAssertFalse(seedYellow.isNeutral)

        // Shaded yellow hold on another part of the wall -> MUST match despite lower lightness (wL = 0.25)
        let shadedYellow = HoldColorMatcher.extractSignature(from: Array(repeating: .init(r: 0.72, g: 0.62, b: 0.10), count: 30))
        XCTAssertTrue(HoldColorMatcher.isSameRouteColor(seed: seedYellow, candidate: shadedYellow, threshold: 20.0))

        // Black hold (neutral) -> MUST NEVER match a yellow hold
        let blackHold = HoldColorMatcher.extractSignature(from: Array(repeating: .init(r: 0.10, g: 0.10, b: 0.11), count: 30))
        XCTAssertTrue(blackHold.isNeutral)
        XCTAssertFalse(HoldColorMatcher.isSameRouteColor(seed: seedYellow, candidate: blackHold, threshold: 28.0))

        // White hold (neutral) -> MUST NEVER match a black hold (wL = 1.0 for neutral)
        let whiteHold = HoldColorMatcher.extractSignature(from: Array(repeating: .init(r: 0.92, g: 0.92, b: 0.90), count: 30))
        XCTAssertTrue(whiteHold.isNeutral)
        XCTAssertFalse(HoldColorMatcher.isSameRouteColor(seed: blackHold, candidate: whiteHold, threshold: 28.0))

        // Red hold (colored) -> MUST NOT match yellow
        let redHold = HoldColorMatcher.extractSignature(from: Array(repeating: .init(r: 0.88, g: 0.16, b: 0.18), count: 30))
        XCTAssertFalse(HoldColorMatcher.isSameRouteColor(seed: seedYellow, candidate: redHold, threshold: 24.0))
    }

    func testWholeWallCandidatesAndSpatialRouteCoherencyRejectWallPanelsAndFarStrayHolds() async throws {
        // Synthetic whole wall:
        // - 3 yellow holds climbing vertically along the left-center line (reachable from seed)
        // - 1 stray yellow hold way over on the far right corner (same color, different route!)
        // - 2 black holds right beside the yellow line (different color, must be rejected!)
        // - 1 huge brownish-yellow painted panel on the far left touching border (must be rejected as wall panel!)
        let W: CGFloat = 480
        let H: CGFloat = 720
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: W, height: H))
        let wall = renderer.image { ctx in
            UIColor(red: 0.50, green: 0.50, blue: 0.49, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

            // Huge painted panel on left border (should NOT be matched as a hold)
            UIColor(red: 0.54, green: 0.38, blue: 0.11, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 120, width: 110, height: 420))

            // Yellow boulder line (bottom -> mid -> top)
            UIColor(red: 0.95, green: 0.84, blue: 0.15, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 190, y: 540, width: 48, height: 42)) // seed (bottom)
            ctx.cgContext.fillEllipse(in: CGRect(x: 205, y: 400, width: 38, height: 34)) // mid
            ctx.cgContext.fillEllipse(in: CGRect(x: 195, y: 265, width: 40, height: 34)) // top

            // Stray unrelated yellow hold far away on top-right
            ctx.cgContext.fillEllipse(in: CGRect(x: 415, y: 80, width: 36, height: 32))

            // Adjacent black holds right next to the yellow line
            UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 260, y: 405, width: 44, height: 36))
            ctx.cgContext.fillEllipse(in: CGRect(x: 255, y: 270, width: 40, height: 34))
        }

        // 1. Scan whole photo offline for clean candidates (don't hit live Roboflow cloud in unit tests)
        let candidates = await AutoWallDetector.detectWholeWallCandidates(in: wall, remoteEndpoint: nil, allowCloudAI: false)
        XCTAssertGreaterThanOrEqual(candidates.count, 5)
        // Huge painted wall panel must NOT appear as an oversized hold
        XCTAssertTrue(candidates.allSatisfy { $0.hold.w <= 0.26 && $0.hold.h <= 0.26 })

        // 2. Tap bottom yellow seed hold & run Match Holds with spatial route coherency ON
        let seedHold = AutoWallDetector.segmentSingleHold(
            in: wall,
            at: NormPoint(x: 214.0 / Double(W), y: 561.0 / Double(H)),
            role: .start
        )
        let seedSig = HoldColorMatcher.extractSignature(for: seedHold, in: wall)

        let matchedWithReach = HoldColorMatcher.matchRouteCandidates(
            seeds: [(seedHold, seedSig)],
            candidates: candidates,
            colorThreshold: 20.0,
            enforceSpatialCoherency: true
        )
        // Must include the mid & top yellow holds along the line
        XCTAssertTrue(matchedWithReach.contains { hypot($0.x - 224.0 / Double(W), $0.y - 417.0 / Double(H)) < 0.06 })
        XCTAssertTrue(matchedWithReach.contains { hypot($0.x - 215.0 / Double(W), $0.y - 282.0 / Double(H)) < 0.06 })
        // Must NOT include the adjacent black holds
        XCTAssertFalse(matchedWithReach.contains { hypot($0.x - 282.0 / Double(W), $0.y - 423.0 / Double(H)) < 0.05 })
        // Must NOT include the stray far-right yellow hold when Route Reach is ON
        XCTAssertFalse(matchedWithReach.contains { hypot($0.x - 433.0 / Double(W), $0.y - 96.0 / Double(H)) < 0.06 })

        // Turning Route Reach OFF ("Whole Wall") finds even the far-right yellow hold
        let matchedWholeWall = HoldColorMatcher.matchRouteCandidates(
            seeds: [(seedHold, seedSig)],
            candidates: candidates,
            colorThreshold: 20.0,
            enforceSpatialCoherency: false
        )
        XCTAssertTrue(matchedWholeWall.contains { hypot($0.x - 433.0 / Double(W), $0.y - 96.0 / Double(H)) < 0.06 })
    }

    func testRoboflowModelIdNormalizationAndInstanceSegmentationPolygonParsing() throws {
        // Model ID normalization accepts raw slugs, full Roboflow Universe URLs, and outline URLs
        XCTAssertEqual(
            RoboflowHoldScanner.normalizeModelId("climbing-holds-seg/2"),
            "climbing-holds-seg/2"
        )
        XCTAssertEqual(
            RoboflowHoldScanner.normalizeModelId("https://universe.roboflow.com/gymteam/climbing-holds-seg/model/3"),
            "climbing-holds-seg/3"
        )
        XCTAssertEqual(
            RoboflowHoldScanner.normalizeModelId("https://outline.roboflow.com/climbing-holds-seg/1?api_key=abc"),
            "climbing-holds-seg/1"
        )

        let url = try XCTUnwrap(RoboflowHoldScanner.buildEndpointURL(modelId: "climbing-hold-detection-7uehq/22"))
        XCTAssertEqual(url.host, "serverless.roboflow.com")
        XCTAssertEqual(url.path, "/climbing-hold-detection-7uehq/22")
        // Security check: API key must NEVER appear in URL query string (header auth only)
        XCTAssertFalse(url.absoluteString.contains("api_key"))

        // Verify RoboflowService uses Authorization: Bearer header + x-www-form-urlencoded + Base64 JPEG body
        let service = RoboflowService(modelId: "climbing-hold-detection-7uehq/22", apiKey: "rf_test_secret")
        let req = try service.makeInferenceRequest(jpegData: Data([0xFF, 0xD8, 0xFF]))
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer rf_test_secret")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertFalse(req.url?.absoluteString.contains("rf_test_secret") == true)

        // Verify Codable decoding of RoboflowInferenceResponse + pixel-to-displayed-frame polygon scaling
        let codableJSON = """
        {
          "image": { "width": 1000, "height": 2000 },
          "predictions": [{
            "x": 500.0, "y": 1000.0, "width": 100.0, "height": 120.0,
            "confidence": 0.94, "class": "hold",
            "points": [{"x": 450.0, "y": 940.0}, {"x": 550.0, "y": 940.0}, {"x": 550.0, "y": 1060.0}]
          }]
        }
        """
        let decoded = try RoboflowService.decodeResponse(from: Data(codableJSON.utf8))
        XCTAssertEqual(decoded.predictions.count, 1)
        XCTAssertEqual(decoded.predictions[0].holdClass, "hold")
        XCTAssertEqual(decoded.predictions[0].points?.count, 3)

        // Aspect-fit scaling: 1000x2000 image inside 400x400 view -> displayed rect is (100, 0, 200, 400)
        let displayRect = RoboflowService.displayedImageRect(for: CGSize(width: 1000, height: 2000), in: CGSize(width: 400, height: 400))
        XCTAssertEqual(displayRect.minX, 100, accuracy: 0.5)
        XCTAssertEqual(displayRect.width, 200, accuracy: 0.5)
        let scaledPt = RoboflowService.scalePoint(RoboflowPoint(x: 500, y: 1000), fromImageSize: CGSize(width: 1000, height: 2000), toDisplayedRect: displayRect)
        XCTAssertEqual(scaledPt.x, 200, accuracy: 0.5)
        XCTAssertEqual(scaledPt.y, 200, accuracy: 0.5)

        // Realistic Roboflow Hosted Instance Segmentation JSON response with:
        // - 1 normal hold polygon (must be parsed as invisible pre-cut mask: inActiveRoute == false)
        // - 1 giant wall-face volume (> 35% of wall) that must be filtered out
        let jsonString = """
        {
          "image": { "width": 1000, "height": 1200 },
          "predictions": [
            {
              "detection_id": "pred-yellow-1",
              "x": 450, "y": 600, "width": 80, "height": 90,
              "confidence": 0.93,
              "class": "hold",
              "points": [
                {"x": 410, "y": 560}, {"x": 485, "y": 555}, {"x": 495, "y": 635},
                {"x": 445, "y": 648}, {"x": 405, "y": 615}
              ]
            },
            {
              "detection_id": "pred-giant-wall",
              "x": 200, "y": 600, "width": 420, "height": 700,
              "confidence": 0.85,
              "class": "volume",
              "points": [
                {"x": 0, "y": 250}, {"x": 420, "y": 250}, {"x": 420, "y": 950}, {"x": 0, "y": 950}
              ]
            }
          ]
        }
        """
        let holds = RoboflowHoldScanner.parseResponse(data: Data(jsonString.utf8))
        XCTAssertEqual(holds.count, 1)
        let h = try XCTUnwrap(holds.first)
        XCTAssertTrue(h.id.hasPrefix("ai-"))
        XCTAssertFalse(h.inActiveRoute) // Invisible pre-cut mask until user taps it on the photo!
        XCTAssertEqual(h.x, 0.448, accuracy: 0.02)
        XCTAssertEqual(h.y, 0.502, accuracy: 0.02)
        XCTAssertGreaterThanOrEqual(h.contour?.count ?? 0, 5)

        // Verify Roboflow Serverless Workflow JSON (`outputs[0].predictions`) + COCO RLE mask decoding
        let workflowJSON = """
        {
          "outputs": [{
            "predictions": {
              "image": { "width": 778, "height": 1024 },
              "predictions": [{
                "detection_id": "wf-hold-1",
                "x": 405.5, "y": 632.0, "width": 29.0, "height": 32.0,
                "confidence": 0.836,
                "class": "hold",
                "rle_mask": {
                  "size": [1024, 778],
                  "counts": "ccW<5fo0<F6L2M4N1O1O00001O0000O101O000O2O0O2O1N1O2N2O1M3N2N2M4L^\\\\U;"
                }
              }]
            }
          }]
        }
        """
        let wfHolds = RoboflowHoldScanner.parseWorkflowResponse(data: Data(workflowJSON.utf8))
        XCTAssertEqual(wfHolds.count, 1)
        let wh = try XCTUnwrap(wfHolds.first)
        XCTAssertFalse(wh.inActiveRoute)
        XCTAssertGreaterThanOrEqual(wh.contour?.count ?? 0, 4)
        XCTAssertEqual(wh.x, 405.5 / 778.0, accuracy: 0.03)
        XCTAssertEqual(wh.y, 632.0 / 1024.0, accuracy: 0.03)
    }
}
