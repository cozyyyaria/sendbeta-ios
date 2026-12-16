import UIKit

/// Active neural network engine available for Crux-style whole-wall hold instance segmentation.
enum AIVisionEngine: String, Equatable, Sendable {
    case coreML = "On-Device Core ML"
    case roboflow = "Roboflow Cloud AI"
    case customServer = "Custom YOLO/SAM2 Server"
    case none = "Not Configured"

    var isRealAI: Bool { self != .none }
}

/// Client & JSON parser for Roboflow Hosted Instance Segmentation API (`outline.roboflow.com`),
/// allowing SendBeta to run pre-trained public climbing-hold YOLO-Seg models over Wi-Fi on Roboflow's free tier.
enum RoboflowHoldScanner {

    static let apiKeyDefaultsKey = "roboflowApiKey"
    static let modelIdDefaultsKey = "roboflowModelId"

    /// Default community-style placeholder shown in Settings UI.
    static let exampleModelId = "climbing-holds-segmentation/1"

    static var storedApiKey: String {
        (UserDefaults.standard.string(forKey: apiKeyDefaultsKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var storedModelId: String {
        normalizeModelId(UserDefaults.standard.string(forKey: modelIdDefaultsKey) ?? "")
    }

    static var isConfigured: Bool {
        !storedApiKey.isEmpty && !storedModelId.isEmpty
    }

    /// Reports the highest-priority real AI engine currently configured on this device.
    static var activeEngine: AIVisionEngine {
        if OnDeviceHoldDetector.isModelBundled { return .coreML }
        if isConfigured { return .roboflow }
        let custom = UserDefaults.standard.string(forKey: "scanWallEndpoint")
        if AutoWallDetector.resolvedEndpointURL(base: custom, path: "/api/scan-wall") != nil {
            return .customServer
        }
        return .none
    }

    /// Normalizes a user-pasted Roboflow model identifier or URL into `<project-slug>/<version>`.
    /// Accepts:
    /// - `"my-climbing-holds/2"`
    /// - `"https://outline.roboflow.com/my-climbing-holds/2?api_key=..."`
    /// - `"https://detect.roboflow.com/my-climbing-holds/2"`
    /// - `"https://universe.roboflow.com/workspace/my-climbing-holds/model/2"`
    static func normalizeModelId(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if let qIdx = s.firstIndex(of: "?") {
            s = String(s[..<qIdx])
        }
        if s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://"),
           let url = URL(string: s) {
            let comps = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            // Handle universe.roboflow.com/<workspace>/<project>/model/<version>
            if let modelIdx = comps.firstIndex(of: "model"), modelIdx >= 1, modelIdx + 1 < comps.count {
                return "\(comps[modelIdx - 1])/\(comps[modelIdx + 1])"
            }
            if comps.count >= 2 {
                return "\(comps[comps.count - 2])/\(comps[comps.count - 1])"
            }
            return comps.joined(separator: "/")
        }
        while s.hasPrefix("/") { s.removeFirst() }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Builds the Roboflow Instance Segmentation inference URL.
    static func buildEndpointURL(
        modelId: String,
        apiKey: String,
        host: String = "outline.roboflow.com",
        confidencePercent: Int = 25,
        overlapPercent: Int = 45
    ) -> URL? {
        let cleanModel = normalizeModelId(modelId)
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty, !cleanKey.isEmpty, cleanModel.contains("/") else { return nil }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.path = "/\(cleanModel)"
        comps.queryItems = [
            URLQueryItem(name: "api_key", value: cleanKey),
            URLQueryItem(name: "confidence", value: "\(min(max(confidencePercent, 5), 95))"),
            URLQueryItem(name: "overlap", value: "\(min(max(overlapPercent, 10), 90))"),
        ]
        return comps.url
    }

    /// Uploads a resized upright JPEG (`maxSide = 1024px`) to Roboflow Hosted Instance Segmentation
    /// and returns crisp normalized `ScannedHold` polygon contours for every climbing hold on the wall.
    static func detectHolds(
        in image: UIImage,
        apiKey: String = storedApiKey,
        modelId: String = storedModelId,
        confidencePercent: Int = 25
    ) async -> (holds: [ScannedHold], errorMessage: String?) {
        let upright = image.normalizedUpImage()
        let resized = resizeForInference(upright, maxSide: 1024)
        guard let jpegData = resized.jpegData(compressionQuality: 0.85) else {
            return ([], "Could not encode wall photo for AI scan.")
        }

        // Try `outline.roboflow.com` (standard instance segmentation host), then `serverless.roboflow.com`
        let hosts = ["outline.roboflow.com", "serverless.roboflow.com"]
        var lastError = "Invalid Roboflow Model ID (expected format: project-name/1)."

        for host in hosts {
            guard let url = buildEndpointURL(
                modelId: modelId,
                apiKey: apiKey,
                host: host,
                confidencePercent: confidencePercent
            ) else {
                return ([], lastError)
            }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 20
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = jpegData.base64EncodedString().data(using: .utf8)

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse {
                    if http.statusCode == 200 {
                        let holds = parseResponse(
                            data: data,
                            fallbackImageSize: resized.size
                        )
                        return (holds, holds.isEmpty ? "AI scan ran but found 0 holds — try lowering confidence or checking the model." : nil)
                    } else if http.statusCode == 401 || http.statusCode == 403 {
                        return ([], "Roboflow API key rejected (HTTP \(http.statusCode)). Check your key in Settings.")
                    } else {
                        lastError = "Roboflow returned HTTP \(http.statusCode) on \(host)."
                        continue
                    }
                }
            } catch {
                lastError = "Network error: \(error.localizedDescription)"
            }
        }
        return ([], lastError)
    }

    /// Parses Roboflow instance segmentation JSON (`predictions[].points` + bounding box fallback)
    /// into normalized, smoothed Crux-style `ScannedHold` polygons.
    static func parseResponse(
        data: Data,
        fallbackImageSize: CGSize = CGSize(width: 1024, height: 1024)
    ) -> [ScannedHold] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let preds = root["predictions"] as? [[String: Any]] else {
            return []
        }

        let imgDict = root["image"] as? [String: Any]
        let imgW = max((imgDict?["width"] as? Double) ?? (imgDict?["width"] as? Int).map(Double.init) ?? Double(fallbackImageSize.width), 1.0)
        let imgH = max((imgDict?["height"] as? Double) ?? (imgDict?["height"] as? Int).map(Double.init) ?? Double(fallbackImageSize.height), 1.0)

        var holds: [ScannedHold] = []
        holds.reserveCapacity(preds.count)

        for (idx, pred) in preds.enumerated() {
            let conf = (pred["confidence"] as? Double) ?? 0.80
            let rawClass = ((pred["class"] as? String) ?? "Hold").trimmingCharacters(in: .whitespacesAndNewlines)
            let classLower = rawClass.lowercased()

            let cxPx = (pred["x"] as? Double) ?? 0
            let cyPx = (pred["y"] as? Double) ?? 0
            let wPx = (pred["width"] as? Double) ?? 0
            let hPx = (pred["height"] as? Double) ?? 0

            var normContour: [NormPoint]? = nil
            var xNorm = min(max(cxPx / imgW, 0), 1)
            var yNorm = min(max(cyPx / imgH, 0), 1)
            var wNorm = min(max(wPx / imgW, 0.012), 1.0)
            var hNorm = min(max(hPx / imgH, 0.012), 1.0)

            if let rawPoints = pred["points"] as? [[String: Any]], rawPoints.count >= 3 {
                var cgPts: [CGPoint] = []
                cgPts.reserveCapacity(rawPoints.count)
                var minX = Double.infinity, maxX = -Double.infinity
                var minY = Double.infinity, maxY = -Double.infinity
                var sumX = 0.0, sumY = 0.0

                for pt in rawPoints {
                    guard let px = (pt["x"] as? Double) ?? (pt["x"] as? Int).map(Double.init),
                          let py = (pt["y"] as? Double) ?? (pt["y"] as? Int).map(Double.init) else { continue }
                    cgPts.append(CGPoint(x: px, y: py))
                    if px < minX { minX = px }
                    if px > maxX { maxX = px }
                    if py < minY { minY = py }
                    if py > maxY { maxY = py }
                    sumX += px; sumY += py
                }

                if cgPts.count >= 3 {
                    let cxP = sumX / Double(cgPts.count)
                    let cyP = sumY / Double(cgPts.count)
                    xNorm = min(max(cxP / imgW, 0), 1)
                    yNorm = min(max(cyP / imgH, 0), 1)
                    wNorm = min(max((maxX - minX) / imgW, 0.012), 1.0)
                    hNorm = min(max((maxY - minY) / imgH, 0.012), 1.0)

                    // Simplify jagged pixel masks (Douglas-Peucker) -> Chaikin smooth -> uniform 2px rim pad
                    var perimeter = 0.0
                    for i in 0..<cgPts.count {
                        let a = cgPts[i], b = cgPts[(i + 1) % cgPts.count]
                        perimeter += hypot(Double(b.x - a.x), Double(b.y - a.y))
                    }
                    let eps = max(1.2, perimeter * 0.014)
                    let simplified = AutoWallDetector.douglasPeuckerClosed(cgPts, epsilon: eps)
                    let baseNorm = (simplified.count >= 3 ? simplified : cgPts).map {
                        NormPoint(x: min(max(Double($0.x) / imgW, 0), 1), y: min(max(Double($0.y) / imgH, 0), 1))
                    }
                    let smoothed = AutoWallDetector.chaikinSmoothClosed(baseNorm, iterations: 1)
                    normContour = AutoWallDetector.expandContourUniformPixels(
                        smoothed,
                        centerPx: CGPoint(x: cxP, y: cyP),
                        marginPx: 2.0,
                        width: imgW,
                        height: imgH
                    )
                }
            }

            // Skip oversized wall-panel / giant macro-volume boxes (> 32% span or > 7% wall area)
            let isGiantWallFace = wNorm > 0.32 || hNorm > 0.32 || (wNorm * hNorm) > 0.075
            if isGiantWallFace { continue }

            let holdType: String = {
                if classLower.contains("volume") { return "Volume" }
                if classLower.contains("jug") { return "Jug" }
                if classLower.contains("crimp") { return "Crimp" }
                if classLower.contains("sloper") { return "Sloper" }
                if classLower.contains("pinch") { return "Pinch" }
                if classLower.contains("foot") || classLower.contains("jib") { return "Foot Chip" }
                let sizeNorm = (wNorm + hNorm) / 2.0
                return sizeNorm > 0.11 ? "Volume" : (sizeNorm > 0.062 ? "Jug" : (sizeNorm > 0.032 ? "Crimp" : "Foot Chip"))
            }()

            let predId = (pred["detection_id"] as? String) ?? "rf-\(idx + 1)"
            holds.append(ScannedHold(
                id: "ai-\(predId.prefix(10))",
                x: xNorm,
                y: yNorm,
                w: wNorm,
                h: hNorm,
                colorName: "AI Hold",
                colorHex: 0xFFFFFF,
                holdType: holdType,
                confidence: conf,
                isStartCandidate: false,
                isManual: false,
                inActiveRoute: false, // Invisible pre-cut mask until user taps it on the photo!
                contour: normContour,
                role: nil
            ))
        }

        // Deduplicate near-identical overlapping predictions (keep higher confidence)
        let sorted = holds.sorted { $0.confidence > $1.confidence }
        var deduped: [ScannedHold] = []
        for h in sorted {
            let dup = deduped.contains { existing in
                let d = hypot(existing.x - h.x, existing.y - h.y)
                return d < min(max(existing.w, existing.h), max(h.w, h.h)) * 0.35
            }
            if !dup { deduped.append(h) }
        }
        return deduped
    }

    private static func resizeForInference(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxSide, longest > 0 else { return image }
        let scale = maxSide / longest
        let newSize = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
