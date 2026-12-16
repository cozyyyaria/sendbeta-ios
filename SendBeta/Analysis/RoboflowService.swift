import SwiftUI
import UIKit

// MARK: - Codable Models for Roboflow Serverless Instance Segmentation

struct RoboflowPoint: Codable, Hashable, Sendable {
    let x: Double
    let y: Double
}

struct RoboflowImageInfo: Codable, Hashable, Sendable {
    let width: Double
    let height: Double
}

struct RoboflowPrediction: Codable, Identifiable, Hashable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let confidence: Double
    let holdClass: String
    let points: [RoboflowPoint]?
    let detectionId: String?

    var id: String {
        detectionId ?? String(format: "%.1f-%.1f-%.1f-%.1f", x, y, width, height)
    }

    var isVolume: Bool {
        holdClass.lowercased().contains("volume")
    }

    enum CodingKeys: String, CodingKey {
        case x, y, width, height, confidence, points
        case holdClass = "class"
        case detectionId = "detection_id"
    }
}

struct RoboflowInferenceResponse: Codable, Hashable, Sendable {
    let image: RoboflowImageInfo?
    let predictions: [RoboflowPrediction]
}

enum RoboflowServiceError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidEndpoint
    case imageEncodingFailed
    case httpError(Int)
    case decodingFailed

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Roboflow API key not configured. Add it in the app's AI Setup (iOS Keychain) or via the ROBOFLOW_API_KEY environment variable."
        case .invalidEndpoint:
            return "Invalid Roboflow model ID or endpoint URL."
        case .imageEncodingFailed:
            return "Could not encode the wall photo as JPEG."
        case .httpError(let code):
            return "Roboflow API returned HTTP \(code)."
        case .decodingFailed:
            return "Could not decode Roboflow predictions JSON."
        }
    }
}

// MARK: - RoboflowService (URLSession + Codable + Header Auth)

/// Native Swift `URLSession` client for Roboflow Serverless Cloud API (`climbing-hold-detection-7uehq/22`).
/// - Loads the API key safely from iOS Keychain, Xcode Scheme environment variable (`ROBOFLOW_API_KEY`),
///   or local `Info.plist` / `.xcconfig` — never hardcoded in source code or committed to Git.
/// - Sends the API key strictly in the `Authorization: Bearer <key>` HTTP header (never in the URL query string).
final class RoboflowService: Sendable {
    static let defaultModelId = "climbing-hold-detection-7uehq/22"
    static let baseHost = "serverless.roboflow.com"

    private let session: URLSession
    private let modelId: String
    private let explicitApiKey: String?

    init(
        modelId: String = RoboflowService.defaultModelId,
        apiKey: String? = nil,
        session: URLSession = .shared
    ) {
        self.modelId = RoboflowHoldScanner.normalizeModelId(modelId)
        self.explicitApiKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session
    }

    /// Resolves the API key safely without ever hardcoding secrets in tracked Swift files:
    /// 1. Explicit key passed to initializer (e.g. unit tests),
    /// 2. Encrypted iOS Keychain (`RoboflowHoldScanner.storedApiKey`),
    /// 3. Runtime environment variable `ROBOFLOW_API_KEY` (Xcode Scheme Run Environment Variables),
    /// 4. Local `.xcconfig` / `Info.plist` value for `ROBOFLOW_API_KEY` (ignored if placeholder).
    func resolveAPIKey() -> String {
        if let explicitApiKey, !explicitApiKey.isEmpty {
            return explicitApiKey
        }
        let keychainKey = RoboflowHoldScanner.storedApiKey
        if !keychainKey.isEmpty {
            return keychainKey
        }
        if let envKey = ProcessInfo.processInfo.environment["ROBOFLOW_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envKey.isEmpty {
            return envKey
        }
        if let plistKey = (Bundle.main.object(forInfoDictionaryKey: "ROBOFLOW_API_KEY") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !plistKey.isEmpty,
           !plistKey.hasPrefix("$("),
           !plistKey.hasPrefix("PASTE_") {
            return plistKey
        }
        return ""
    }

    /// Builds a `POST` request to `https://serverless.roboflow.com/<modelId>` using `Authorization: Bearer` header auth
    /// (never placing `api_key` in the URL query string) and Base64-encoded JPEG body.
    func makeInferenceRequest(
        jpegData: Data,
        confidencePercent: Int = 40,
        overlapPercent: Int = 30
    ) throws -> URLRequest {
        let key = resolveAPIKey()
        guard !key.isEmpty else { throw RoboflowServiceError.missingAPIKey }
        guard let url = RoboflowHoldScanner.buildEndpointURL(
            modelId: modelId,
            host: Self.baseHost,
            confidencePercent: confidencePercent,
            overlapPercent: overlapPercent
        ) else {
            throw RoboflowServiceError.invalidEndpoint
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = jpegData.base64EncodedString().data(using: .utf8)
        return request
    }

    /// Sends an upright `UIImage` to Roboflow Serverless and decodes the `predictions` array via `Codable`.
    func detectHolds(
        in image: UIImage,
        confidencePercent: Int = RoboflowHoldScanner.storedConfidencePercent,
        overlapPercent: Int = 30,
        maxSide: CGFloat = 1280
    ) async throws -> (predictions: [RoboflowPrediction], imageSize: CGSize) {
        let upright = image.normalizedUpImage()
        let resized = Self.resizePreservingAspect(upright, maxSide: maxSide)
        guard let jpegData = resized.jpegData(compressionQuality: 0.90) else {
            throw RoboflowServiceError.imageEncodingFailed
        }

        let request = try makeInferenceRequest(
            jpegData: jpegData,
            confidencePercent: confidencePercent,
            overlapPercent: overlapPercent
        )
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw RoboflowServiceError.httpError(http.statusCode)
        }

        let decoded = try Self.decodeResponse(from: data)
        let sourceSize: CGSize = {
            if let info = decoded.image, info.width > 0, info.height > 0 {
                return CGSize(width: info.width, height: info.height)
            }
            return resized.size
        }()
        return (decoded.predictions, sourceSize)
    }

    static func decodeResponse(from data: Data) throws -> RoboflowInferenceResponse {
        do {
            return try JSONDecoder().decode(RoboflowInferenceResponse.self, from: data)
        } catch {
            throw RoboflowServiceError.decodingFailed
        }
    }

    /// Scales a Roboflow polygon point from original image pixel space into a SwiftUI displayed image `CGRect`.
    static func scalePoint(
        _ pt: RoboflowPoint,
        fromImageSize imageSize: CGSize,
        toDisplayedRect rect: CGRect
    ) -> CGPoint {
        let sx = rect.width / max(imageSize.width, 1)
        let sy = rect.height / max(imageSize.height, 1)
        return CGPoint(
            x: rect.minX + CGFloat(pt.x) * sx,
            y: rect.minY + CGFloat(pt.y) * sy
        )
    }

    /// Computes the aspect-fit `CGRect` where `image` is drawn inside a container of size `containerSize`.
    static func displayedImageRect(for imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - w) / 2,
            y: (containerSize.height - h) / 2,
            width: w,
            height: h
        )
    }

    private static func resizePreservingAspect(_ image: UIImage, maxSide: CGFloat) -> UIImage {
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

// MARK: - SwiftUI Overlay View (Canvas + Scaled Polygon Paths)

/// Reusable SwiftUI overlay that renders a climbing wall photo and scales every Roboflow `hold` and `volume`
/// polygon from pixel coordinates onto the aspect-fit displayed image frame with Crux-style smooth white outlines.
struct RoboflowHoldOverlayView: View {
    let image: UIImage
    let predictions: [RoboflowPrediction]
    var sourceImageSize: CGSize? = nil
    var selectedIDs: Set<String>? = nil
    var dimBackground: Bool = true
    var onTapPrediction: ((RoboflowPrediction) -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            let upright = image.normalizedUpImage()
            let imgSize = sourceImageSize ?? upright.size
            let displayRect = RoboflowService.displayedImageRect(for: upright.size, in: geo.size)

            Canvas { ctx, _ in
                let swiftImg = Image(uiImage: upright)
                ctx.draw(swiftImg, in: displayRect)

                let activePreds: [RoboflowPrediction] = {
                    if let selectedIDs {
                        return predictions.filter { selectedIDs.contains($0.id) }
                    }
                    return predictions
                }()

                // Crux-style spotlight dim: dim the gym wall while active hold cutouts shine at 100% brightness
                if dimBackground && !activePreds.isEmpty {
                    ctx.fill(Path(displayRect), with: .color(.black.opacity(0.44)))
                    for pred in activePreds {
                        let shape = polygonPath(for: pred, imageSize: imgSize, in: displayRect)
                        var clipped = ctx
                        clipped.clip(to: shape)
                        clipped.draw(swiftImg, in: displayRect)
                    }
                }

                // 2-pass crisp outlines: subtle dark halo + solid white stroke (holds) or lime accent (volumes)
                for pred in activePreds {
                    let shape = polygonPath(for: pred, imageSize: imgSize, in: displayRect)
                    let strokeColor: Color = pred.isVolume ? .lime : .white
                    ctx.stroke(
                        shape,
                        with: .color(Color.black.opacity(0.38)),
                        style: StrokeStyle(lineWidth: 6.0, lineCap: .round, lineJoin: .round)
                    )
                    ctx.stroke(
                        shape,
                        with: .color(strokeColor),
                        style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
                    )
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let onTapPrediction else { return }
                if let hit = predictions.last(where: { pred in
                    polygonPath(for: pred, imageSize: imgSize, in: displayRect).contains(location)
                }) {
                    onTapPrediction(hit)
                }
            }
        }
        .background(Color.ink)
    }

    private func polygonPath(
        for pred: RoboflowPrediction,
        imageSize: CGSize,
        in rect: CGRect
    ) -> Path {
        if let pts = pred.points, pts.count >= 3 {
            let scaled = pts.map { RoboflowService.scalePoint($0, fromImageSize: imageSize, toDisplayedRect: rect) }
            return ScannedHold.smoothClosedPath(points: scaled)
        }
        let sx = rect.width / max(imageSize.width, 1)
        let sy = rect.height / max(imageSize.height, 1)
        let w = CGFloat(pred.width) * sx
        let h = CGFloat(pred.height) * sy
        let cx = rect.minX + CGFloat(pred.x) * sx
        let cy = rect.minY + CGFloat(pred.y) * sy
        return Path(ellipseIn: CGRect(x: cx - w / 2, y: cy - h / 2, width: max(w, 12), height: max(h, 12)))
    }
}
