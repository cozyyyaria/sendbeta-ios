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
    }
}
