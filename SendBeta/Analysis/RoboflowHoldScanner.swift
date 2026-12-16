import UIKit
import Security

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
    private static let keychainService = "io.github.cozyyyaria.sendbeta.vision"
    private static let keychainAccount = "roboflow_api_key"

    /// Latest high-accuracy ClimbTag climbing-holds Instance Segmentation model (matches Roboflow "Try This Model").
    static let defaultModelId = "climbing-hold-detection-7uehq/22"
    static let exampleModelId = defaultModelId
    static let defaultWorkflowPath = "ariana-cruz/general-segmentation-api"
    static let confidenceDefaultsKey = "roboflowConfidencePercent"

    static var storedConfidencePercent: Int {
        let saved = UserDefaults.standard.integer(forKey: confidenceDefaultsKey)
        return saved >= 10 && saved <= 95 ? saved : 40 // Matches Roboflow "Try This Model" default (40%)
    }

    /// Stores or clears the user's Roboflow API key securely in the iOS Keychain (encrypted on device, never in project files).
    static func saveApiKey(_ rawKey: String) {
        let clean = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // Clear any legacy UserDefaults value so it never sits in plaintext preferences
        UserDefaults.standard.removeObject(forKey: apiKeyDefaultsKey)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return }

        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    /// Reads the Roboflow API key from the encrypted iOS Keychain (or runtime `ROBOFLOW_API_KEY` env var).
    static var storedApiKey: String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data,
           let str = String(data: data, encoding: .utf8) {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let envKey = ProcessInfo.processInfo.environment["ROBOFLOW_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envKey.isEmpty {
            return envKey
        }
        return ""
    }

    static var storedModelId: String {
        let saved = normalizeModelId(UserDefaults.standard.string(forKey: modelIdDefaultsKey) ?? "")
        // Auto-upgrade old default ClimbTag versions (/1, /5, /11) to the latest high-accuracy /22
        if saved.isEmpty || saved == "climbing-hold-detection-7uehq/1" || saved == "climbing-hold-detection-7uehq/5" || saved == "climbing-hold-detection-7uehq/11" {
            return defaultModelId
        }
        return saved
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

    /// Builds the Roboflow Instance Segmentation inference URL (never embeds API keys in query strings).
    static func buildEndpointURL(
        modelId: String,
        host: String = "serverless.roboflow.com",
        confidencePercent: Int = 40,
        overlapPercent: Int = 30
    ) -> URL? {
        let cleanModel = normalizeModelId(modelId)
        guard !cleanModel.isEmpty, cleanModel.contains("/") else { return nil }
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.path = "/\(cleanModel)"
        comps.queryItems = [
            URLQueryItem(name: "confidence", value: "\(min(max(confidencePercent, 5), 95))"),
            URLQueryItem(name: "overlap", value: "\(min(max(overlapPercent, 10), 90))"),
        ]
        return comps.url
    }

    /// Uploads a high-res upright JPEG (`maxSide = 1280px`) to Roboflow Hosted Instance Segmentation
    /// using `Authorization: Bearer` header authentication (never query-string auth) and returns faithful
    /// normalized `ScannedHold` polygon contours matching Roboflow's "Try This Model" preview.
    static func detectHolds(
        in image: UIImage,
        apiKey: String = storedApiKey,
        modelId: String = storedModelId,
        confidencePercent: Int = storedConfidencePercent
    ) async -> (holds: [ScannedHold], errorMessage: String?) {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            return ([], "Roboflow API key not set. Paste it in Wand -> AI Hold Scanner Setup (stored in iOS Keychain).")
        }
        let upright = image.normalizedUpImage()
        let resized = resizeForInference(upright, maxSide: 1280)
        guard let jpegData = resized.jpegData(compressionQuality: 0.90) else {
            return ([], "Could not encode wall photo for AI scan.")
        }

        // Try `serverless.roboflow.com` (Roboflow's current hosted inference host), then `outline.roboflow.com`
        let hosts = ["serverless.roboflow.com", "outline.roboflow.com"]
        var lastError = "Invalid Roboflow Model ID (expected format: project-name/22)."

        for host in hosts {
            guard let url = buildEndpointURL(
                modelId: modelId,
                host: host,
                confidencePercent: confidencePercent
            ) else {
                return ([], lastError)
            }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 25
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
            req.httpBody = jpegData.base64EncodedString().data(using: .utf8)

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse {
                    if http.statusCode == 200 {
                        let holds = parseResponse(
                            data: data,
                            fallbackImageSize: resized.size
                        )
                        if !holds.isEmpty {
                            return (holds, nil)
                        }
                        lastError = "AI scan ran but found 0 holds — trying fallback."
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

        // Fallback: Roboflow Serverless Workflow (`ariana-cruz/general-segmentation-api`)
        let wf = await detectViaWorkflow(
            jpegData: jpegData,
            imageSize: resized.size,
            apiKey: cleanKey,
            workflowPath: defaultWorkflowPath
        )
        if !wf.holds.isEmpty {
            return (wf.holds, nil)
        }
        return ([], wf.errorMessage ?? lastError)
    }

    /// Calls a Roboflow Serverless Workflow (`POST https://serverless.roboflow.com/infer/workflows/<workspace>/<workflow_id>`)
    /// with `Authorization: Bearer` header auth, decoding both polygon `points` and COCO compressed `rle_mask` outputs.
    static func detectViaWorkflow(
        jpegData: Data,
        imageSize: CGSize,
        apiKey: String,
        workflowPath: String = defaultWorkflowPath
    ) async -> (holds: [ScannedHold], errorMessage: String?) {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty,
              let url = URL(string: "https://serverless.roboflow.com/infer/workflows/\(workflowPath)") else {
            return ([], "Invalid workflow URL or API key")
        }
        let payload: [String: Any] = [
            "inputs": [
                "image": [
                    "type": "base64",
                    "value": jpegData.base64EncodedString()
                ],
                "classes": "hold, volume"
            ]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return ([], "Could not encode workflow request")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.httpBody = body

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return ([], "Workflow returned HTTP \(code)")
            }
            let holds = parseWorkflowResponse(data: data, fallbackImageSize: imageSize)
            return (holds, holds.isEmpty ? "Workflow returned 0 holds" : nil)
        } catch {
            return ([], error.localizedDescription)
        }
    }

    /// Parses Roboflow Serverless Workflow JSON (`outputs[0].predictions.predictions`) including COCO RLE masks.
    static func parseWorkflowResponse(
        data: Data,
        fallbackImageSize: CGSize = CGSize(width: 1024, height: 1024)
    ) -> [ScannedHold] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outputs = root["outputs"] as? [[String: Any]],
              let first = outputs.first,
              let predContainer = first["predictions"] as? [String: Any],
              let nestedData = try? JSONSerialization.data(withJSONObject: predContainer) else {
            return []
        }
        return parseResponse(data: nestedData, fallbackImageSize: fallbackImageSize)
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

                    // Preserve Roboflow's exact neural polygon shape (matches "Try This Model" preview 1:1):
                    // Use ultra-light Douglas-Peucker only to drop collinear pixel stair-steps — NO Chaikin shrinking
                    // and NO radial centroid expansion that warps concave holds, pyramids, or curved jugs!
                    var perimeter = 0.0
                    for i in 0..<cgPts.count {
                        let a = cgPts[i], b = cgPts[(i + 1) % cgPts.count]
                        perimeter += hypot(Double(b.x - a.x), Double(b.y - a.y))
                    }
                    let eps = max(0.75, perimeter * 0.0045)
                    let simplified = AutoWallDetector.douglasPeuckerClosed(cgPts, epsilon: eps)
                    let kept = simplified.count >= 4 ? simplified : cgPts
                    normContour = kept.map {
                        NormPoint(x: min(max(Double($0.x) / imgW, 0), 1), y: min(max(Double($0.y) / imgH, 0), 1))
                    }
                }
            } else if let rle = pred["rle_mask"] as? [String: Any],
                      let sizeArr = rle["size"] as? [Int], sizeArr.count == 2,
                      let countsStr = rle["counts"] as? String {
                let rleH = sizeArr[0], rleW = sizeArr[1]
                let pixels = decodeCocoRLEPixels(counts: countsStr, height: rleH, width: rleW)
                if pixels.count >= 8 {
                    var sumX = 0.0, sumY = 0.0
                    var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
                    for p in pixels {
                        sumX += Double(p.x); sumY += Double(p.y)
                        if p.x < minX { minX = p.x }
                        if p.x > maxX { maxX = p.x }
                        if p.y < minY { minY = p.y }
                        if p.y > maxY { maxY = p.y }
                    }
                    let cxP = sumX / Double(pixels.count)
                    let cyP = sumY / Double(pixels.count)
                    xNorm = min(max(cxP / Double(rleW), 0), 1)
                    yNorm = min(max(cyP / Double(rleH), 0), 1)
                    wNorm = min(max(Double(maxX - minX + 1) / Double(rleW), 0.012), 1.0)
                    hNorm = min(max(Double(maxY - minY + 1) / Double(rleH), 0.012), 1.0)
                    let rawC = AutoWallDetector.extractHoldContour(pixels: pixels, cxPx: cxP, cyPx: cyP, width: rleW, height: rleH)
                    normContour = rawC.count >= 3 ? rawC : nil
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

    /// Decodes a COCO compressed LEB128 RLE mask string (`counts`, column-major `[H, W]`) into foreground `(x, y)` pixels.
    static func decodeCocoRLEPixels(counts: String, height: Int, width: Int) -> [(x: Int, y: Int)] {
        guard height > 0, width > 0 else { return [] }
        let bytes = Array(counts.utf8)
        var runs: [Int] = []
        var i = 0
        let n = bytes.count
        while i < n {
            var val = 0
            var shift = 0
            var more = true
            var lastChunk = 0
            while more && i < n {
                let c = Int(bytes[i]) - 48
                i += 1
                val |= (c & 0x1F) << shift
                more = (c & 0x20) != 0
                lastChunk = c
                shift += 5
            }
            if runs.count > 2 && (lastChunk & 0x10) != 0 {
                val |= (-1 << shift)
            }
            if runs.count > 2 {
                val += runs[runs.count - 2]
            }
            runs.append(max(val, 0))
        }

        let total = height * width
        var pixels: [(x: Int, y: Int)] = []
        var pos = 0
        var isFg = false
        for len in runs {
            let end = min(pos + len, total)
            if isFg {
                for idx in pos..<end {
                    let x = idx / height
                    let y = idx - x * height
                    pixels.append((x, y))
                }
            }
            pos = end
            isFg.toggle()
            if pos >= total { break }
        }
        return pixels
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
