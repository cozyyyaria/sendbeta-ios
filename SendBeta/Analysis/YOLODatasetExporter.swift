import Foundation
import UIKit

/// Exports verified SendBeta wall photos and hold polygon contours in standard YOLOv8-seg format
/// so climbers can fine-tune a custom Core ML `HoldSeg.mlpackage` on their own gym's holds and lighting.
///
/// Format per line: `<class_id> x1 y1 x2 y2 ... xn yn` (all coordinates normalized 0...1).
enum YOLODatasetExporter {

    /// Canonical class table matching `GripType` / `ScannedHold.holdType` for YOLO-seg training.
    static let classNames: [String] = [
        "jug",
        "crimp",
        "pinch",
        "sloper",
        "pocket",
        "volume",
        "foot_chip",
        "hold"
    ]

    static func classIndex(for holdType: String) -> Int {
        let key = holdType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "jug": return 0
        case "crimp": return 1
        case "pinch": return 2
        case "sloper": return 3
        case "pocket": return 4
        case "volume": return 5
        case "foot chip", "foot_chip", "smear": return 6
        default: return 7
        }
    }

    /// Formats one YOLO-seg annotation file (one normalized polygon per line) for the given holds.
    static func formatLabelFile(holds: [ScannedHold]) -> String {
        holds.compactMap { hold -> String? in
            let cls = classIndex(for: hold.holdType)
            let polygon = polygonPoints(for: hold)
            guard polygon.count >= 3 else { return nil }
            let coords = polygon.map { pt in
                let x = min(max(pt.x, 0), 1)
                let y = min(max(pt.y, 0), 1)
                return String(format: "%.5f %.5f", x, y)
            }.joined(separator: " ")
            return "\(cls) \(coords)"
        }.joined(separator: "\n")
    }

    /// Generates `data.yaml` describing the exported YOLOv8-seg dataset classes.
    static func formatDataYAML() -> String {
        let namesBlock = classNames.enumerated()
            .map { "  \($0.offset): \($0.element)" }
            .joined(separator: "\n")
        return """
        # SendBeta YOLOv8-seg Dataset Export
        # Train with: yolo segment train data=data.yaml model=yolov8n-seg.pt imgsz=640 epochs=80
        # Export to Core ML: yolo export model=best.pt format=coreml nms=True
        # Then drop the resulting HoldSeg.mlpackage into Xcode (OnDeviceHoldDetector auto-loads it).
        path: .
        train: images
        val: images
        names:
        \(namesBlock)
        """
    }

    /// Writes a self-contained folder in `Documents/yolo_export/<slug>/` with `data.yaml`,
    /// `images/<slug>.jpg`, and `labels/<slug>.txt`, returning the exported folder URL for ShareLink.
    static func exportSingle(image: UIImage, holds: [ScannedHold], routeName: String) -> URL? {
        guard !holds.isEmpty, let jpeg = image.jpegData(compressionQuality: 0.92) else { return nil }
        let fm = FileManager.default
        let slug = sanitize(routeName) + "_\(Int(Date().timeIntervalSince1970))"
        let baseDir = MediaFiles.documents
            .appendingPathComponent("yolo_export", isDirectory: true)
            .appendingPathComponent(slug, isDirectory: true)
        let imagesDir = baseDir.appendingPathComponent("images", isDirectory: true)
        let labelsDir = baseDir.appendingPathComponent("labels", isDirectory: true)
        do {
            try fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: labelsDir, withIntermediateDirectories: true)
            try jpeg.write(to: imagesDir.appendingPathComponent("\(slug).jpg"), options: .atomic)
            try formatLabelFile(holds: holds).write(
                to: labelsDir.appendingPathComponent("\(slug).txt"),
                atomically: true,
                encoding: .utf8
            )
            try formatDataYAML().write(
                to: baseDir.appendingPathComponent("data.yaml"),
                atomically: true,
                encoding: .utf8
            )
            return baseDir
        } catch {
            return nil
        }
    }

    /// Exports ALL annotated routes that have a wall photo + holds into one combined YOLO-seg dataset folder.
    @MainActor
    static func exportDataset(routes: [Route]) -> (url: URL, routeCount: Int, holdCount: Int)? {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        let baseDir = MediaFiles.documents
            .appendingPathComponent("yolo_export", isDirectory: true)
            .appendingPathComponent("sendbeta_yolo_\(stamp)", isDirectory: true)
        let imagesDir = baseDir.appendingPathComponent("images", isDirectory: true)
        let labelsDir = baseDir.appendingPathComponent("labels", isDirectory: true)
        do {
            try fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: labelsDir, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        var exportedRoutes = 0
        var totalHolds = 0
        for (idx, route) in routes.enumerated() {
            guard let photoURL = MediaFiles.photoURL(route.photoFileName),
                  let data = try? Data(contentsOf: photoURL) else { continue }
            let payload = RouteBetaPayload.decode(route.betaSequenceJSON)
            let active = payload.holds.filter(\.inActiveRoute)
            guard !active.isEmpty else { continue }

            let stem = "\(sanitize(route.name))_\(idx + 1)"
            let labelText = formatLabelFile(holds: active)
            guard !labelText.isEmpty else { continue }
            do {
                try data.write(to: imagesDir.appendingPathComponent("\(stem).jpg"), options: .atomic)
                try labelText.write(to: labelsDir.appendingPathComponent("\(stem).txt"), atomically: true, encoding: .utf8)
                exportedRoutes += 1
                totalHolds += active.count
            } catch {
                continue
            }
        }

        guard exportedRoutes > 0 else {
            try? fm.removeItem(at: baseDir)
            return nil
        }
        try? formatDataYAML().write(to: baseDir.appendingPathComponent("data.yaml"), atomically: true, encoding: .utf8)
        return (baseDir, exportedRoutes, totalHolds)
    }

    private static func polygonPoints(for hold: ScannedHold) -> [NormPoint] {
        if let contour = hold.contour, contour.count >= 3 {
            return contour
        }
        // Fallback 8-point ellipse around the bounding box for manually dropped holds
        let rx = max(hold.w / 2, 0.01)
        let ry = max(hold.h / 2, 0.01)
        return (0..<8).map { i in
            let theta = Double(i) * (.pi * 2.0 / 8.0)
            return NormPoint(x: hold.x + cos(theta) * rx, y: hold.y + sin(theta) * ry)
        }
    }

    private static func sanitize(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let cleaned = name.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let s = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return s.isEmpty ? "route" : String(s.prefix(32))
    }
}
