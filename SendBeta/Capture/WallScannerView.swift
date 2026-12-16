import SwiftUI
import SwiftData
import PhotosUI
import Accelerate
import CoreML
import Vision

struct CaptureQualityReport: Equatable, Sendable {
    let sharpnessScore: Int
    let glarePercent: Double
    let darkPercent: Double
    let isCrisp: Bool
    let isBalanced: Bool
    let message: String
}

enum WallImageQualityChecker {
    /// Computes variance of the Laplacian (blur check) + highlight glare % on a downscaled grayscale buffer.
    static func analyze(_ image: UIImage) -> CaptureQualityReport {
        let upright = image.normalizedUpImage()
        guard let cg = upright.cgImage else {
            return CaptureQualityReport(
                sharpnessScore: 0, glarePercent: 0, darkPercent: 0,
                isCrisp: false, isBalanced: false, message: "Could not read image."
            )
        }
        let targetW = 320
        let targetH = max(180, Int(Double(cg.height) / Double(max(cg.width, 1)) * Double(targetW)))
        var gray = [UInt8](repeating: 0, count: targetW * targetH)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &gray,
            width: targetW,
            height: targetH,
            bitsPerComponent: 8,
            bytesPerRow: targetW,
            space: cs,
            bitmapInfo: 0
        ) else {
            return CaptureQualityReport(
                sharpnessScore: 150, glarePercent: 1, darkPercent: 1,
                isCrisp: true, isBalanced: true, message: "Ready to scan."
            )
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))

        var glare = 0, dark = 0
        for px in gray {
            if px > 246 { glare += 1 }
            if px < 22 { dark += 1 }
        }

        // 3×3 discrete Laplacian variance
        var sum = 0.0, sumSq = 0.0, count = 0.0
        for y in 1..<(targetH - 1) {
            for x in 1..<(targetW - 1) {
                let i = y * targetW + x
                let lap = Double(
                    Int(gray[i - targetW]) + Int(gray[i + targetW]) +
                    Int(gray[i - 1]) + Int(gray[i + 1]) - 4 * Int(gray[i])
                )
                sum += lap
                sumSq += lap * lap
                count += 1
            }
        }
        let mean = sum / max(count, 1)
        let variance = max(0, sumSq / max(count, 1) - mean * mean)
        let score = Int(variance.rounded())

        let total = Double(targetW * targetH)
        let glarePct = (Double(glare) / total) * 100
        let darkPct = (Double(dark) / total) * 100

        let crisp = score >= 130
        let balanced = glarePct <= 9.0 && darkPct <= 28.0
        let msg: String
        if !crisp {
            msg = "Frame looks blurry (score \(score)) — hold steady or step back before scanning."
        } else if glarePct > 9.0 {
            msg = "Overhead spotlight glare (\(String(format: "%.1f", glarePct))%) — tap wall to lock exposure."
        } else if darkPct > 28.0 {
            msg = "Wall face is underexposed — brighten shot so dark holds separate cleanly."
        } else {
            msg = "Crisp focus & balanced exposure — ready to detect holds."
        }

        return CaptureQualityReport(
            sharpnessScore: score,
            glarePercent: glarePct,
            darkPercent: darkPct,
            isCrisp: crisp,
            isBalanced: balanced,
            message: msg
        )
    }
}

struct CandidateCluster: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let colorHex: UInt32
    let estimatedGrade: String
    let holdIds: Set<String>
}

/// Optional on-device Core ML hold detector (e.g. a bundled YOLOv8n-seg `.mlpackage` compiled to `.mlmodelc`).
/// Automatically runs when `HoldSeg.mlmodelc` or `YOLOv8HoldSeg.mlmodelc` is added to the app bundle.
enum OnDeviceHoldDetector {
    private static let modelNames = ["HoldDetector", "HoldSeg", "YOLOv11HoldSeg", "YOLOv8HoldSeg", "ClimbTagYOLO"]

    static var isModelBundled: Bool { bundledModelURL != nil }

    private static var bundledModelURL: URL? {
        for name in modelNames {
            if let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") {
                return url
            }
        }
        return nil
    }

    static func detectHolds(in image: UIImage, minConfidence: Float = 0.28) -> [ScannedHold]? {
        guard let url = bundledModelURL else { return nil }
        return YOLOSegDecoder.runSegmentation(
            modelURL: url,
            on: image,
            confThreshold: Double(minConfidence)
        )
    }
}

/// Clusters detected holds by their interior elliptical mask CIELAB color, filtering out BOTH:
/// 1. low-saturation white chalk pixels, and
/// 2. surrounding wall-texture pixels estimated from an outer ring around each hold.
enum HoldColorClusterer {
    struct LAB: Equatable, Sendable {
        let l: Double
        let a: Double
        let b: Double
    }

    static func rgbToLab(r: Double, g: Double, b: Double) -> LAB {
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        let rl = linear(r), gl = linear(g), bl = linear(b)
        let x = (rl * 0.4124 + gl * 0.3576 + bl * 0.1805) / 0.95047
        let y = (rl * 0.2126 + gl * 0.7152 + bl * 0.0722) / 1.00000
        let z = (rl * 0.0193 + gl * 0.1192 + bl * 0.9505) / 1.08883
        func f(_ t: Double) -> Double {
            t > 0.008856 ? cbrt(t) : (7.787 * t + 16.0 / 116.0)
        }
        let fx = f(x), fy = f(y), fz = f(z)
        return LAB(l: 116.0 * fy - 16.0, a: 500.0 * (fx - fy), b: 200.0 * (fy - fz))
    }

    static func deltaE(_ p: LAB, _ q: LAB) -> Double {
        let dl = p.l - q.l, da = p.a - q.a, db = p.b - q.b
        return sqrt(dl * dl + da * da + db * db)
    }

    /// Samples the interior elliptical mask of each hold, discarding chalky white pixels and pixels
    /// matching the surrounding wall background ring, then groups holds into candidate route clusters.
    static func cluster(
        holds: [ScannedHold],
        in image: UIImage,
        cmPerNormUnit: Double? = nil,
        deltaEThreshold: Double = 24.0
    ) -> ([ScannedHold], [CandidateCluster]) {
        let upright = image.normalizedUpImage()
        guard !holds.isEmpty, let cg = upright.cgImage else { return (holds, []) }
        let width = cg.width, height = cg.height
        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let ctx = CGContext(
            data: &rgba, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return (holds, []) }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

        var updatedHolds = holds
        var holdLabs: [(index: Int, lab: LAB, hex: UInt32)] = []

        func pixelRGB(x: Int, y: Int) -> (Double, Double, Double) {
            let cx = min(max(x, 0), width - 1)
            let cy = min(max(y, 0), height - 1)
            let off = cy * bytesPerRow + cx * 4
            return (Double(rgba[off]) / 255.0, Double(rgba[off + 1]) / 255.0, Double(rgba[off + 2]) / 255.0)
        }

        for (idx, hold) in holds.enumerated() {
            let cx = hold.x * Double(width)
            let cy = hold.y * Double(height)
            let rx = max(3.0, hold.w * Double(width) * 0.5)
            let ry = max(3.0, hold.h * Double(height) * 0.5)

            // 1. Estimate local wall texture color from an outer ring (1.25× radius)
            var wallR = 0.0, wallG = 0.0, wallB = 0.0, wallN = 0.0
            for step in 0..<12 {
                let theta = Double(step) * (.pi * 2.0 / 12.0)
                let wx = Int((cx + cos(theta) * rx * 1.28).rounded())
                let wy = Int((cy + sin(theta) * ry * 1.28).rounded())
                if wx >= 0, wx < width, wy >= 0, wy < height {
                    let (r, g, b) = pixelRGB(x: wx, y: wy)
                    wallR += r; wallG += g; wallB += b; wallN += 1
                }
            }
            let wallLab: LAB? = wallN > 0 ? rgbToLab(r: wallR / wallN, g: wallG / wallN, b: wallB / wallN) : nil

            // 2. Sample inner elliptical mask (<= 0.72 of semi-axes), filtering white chalk + wall background
            let x0 = max(0, Int((cx - rx * 0.72).rounded()))
            let x1 = min(width - 1, Int((cx + rx * 0.72).rounded()))
            let y0 = max(0, Int((cy - ry * 0.72).rounded()))
            let y1 = min(height - 1, Int((cy + ry * 0.72).rounded()))

            var rSum = 0.0, gSum = 0.0, bSum = 0.0, n = 0.0
            var nonChalkR = 0.0, nonChalkG = 0.0, nonChalkB = 0.0, nonChalkN = 0.0
            var fallbackR = 0.0, fallbackG = 0.0, fallbackB = 0.0, fallbackN = 0.0

            for y in stride(from: y0, through: y1, by: max(1, (y1 - y0) / 7)) {
                for x in stride(from: x0, through: x1, by: max(1, (x1 - x0) / 7)) {
                    let nx = (Double(x) - cx) / max(rx * 0.72, 1)
                    let ny = (Double(y) - cy) / max(ry * 0.72, 1)
                    guard nx * nx + ny * ny <= 1.0 else { continue } // inside elliptical hold mask

                    let (r, g, b) = pixelRGB(x: x, y: y)
                    fallbackR += r; fallbackG += g; fallbackB += b; fallbackN += 1

                    let maxC = max(r, g, b), minC = min(r, g, b)
                    let sat = maxC > 0 ? (maxC - minC) / maxC : 0
                    // Ignore white chalk pixels (high brightness + low saturation)
                    if maxC > 0.78 && sat < 0.18 { continue }
                    nonChalkR += r; nonChalkG += g; nonChalkB += b; nonChalkN += 1

                    // Ignore wall-texture pixels that bleed inside the bounding box
                    if let wallLab, deltaE(rgbToLab(r: r, g: g, b: b), wallLab) < 13.0 { continue }
                    rSum += r; gSum += g; bSum += b; n += 1
                }
            }

            let rAvg: Double
            let gAvg: Double
            let bAvg: Double
            if n > 0 {
                rAvg = rSum / n; gAvg = gSum / n; bAvg = bSum / n
            } else if nonChalkN > 0 {
                rAvg = nonChalkR / nonChalkN; gAvg = nonChalkG / nonChalkN; bAvg = nonChalkB / nonChalkN
            } else if fallbackN > 0 {
                rAvg = fallbackR / fallbackN; gAvg = fallbackG / fallbackN; bAvg = fallbackB / fallbackN
            } else {
                rAvg = 0.85; gAvg = 1.0; bAvg = 0.32
            }

            let hex = (UInt32((rAvg * 255).rounded()) << 16)
                | (UInt32((gAvg * 255).rounded()) << 8)
                | UInt32((bAvg * 255).rounded())
            let label = colorName(for: hex)
            updatedHolds[idx].colorHex = hex
            updatedHolds[idx].colorName = label
            holdLabs.append((idx, rgbToLab(r: rAvg, g: gAvg, b: bAvg), hex))
        }

        // Greedy CIELAB clustering
        var groups: [(center: LAB, hex: UInt32, indices: [Int])] = []
        for item in holdLabs {
            if let match = groups.firstIndex(where: { deltaE($0.center, item.lab) <= deltaEThreshold }) {
                groups[match].indices.append(item.index)
            } else {
                groups.append((item.lab, item.hex, [item.index]))
            }
        }

        let clusters = groups
            .sorted { $0.indices.count > $1.indices.count }
            .enumerated()
            .map { idx, g -> CandidateCluster in
                let ids = Set(g.indices.map { updatedHolds[$0].id })
                let subset = g.indices.map { idx -> ScannedHold in
                    var h = updatedHolds[idx]
                    h.inActiveRoute = true
                    return h
                }
                let spatial = RouteSpatialAnalyzer.analyze(holds: subset, cmPerNormUnit: cmPerNormUnit)
                let colorLabel = colorName(for: g.hex)
                return CandidateCluster(
                    id: "cluster-\(idx)",
                    name: "\(colorLabel) Route (\(ids.count))",
                    colorHex: g.hex,
                    estimatedGrade: spatial.estimatedGrade,
                    holdIds: ids
                )
            }

        return (updatedHolds, clusters)
    }

    private static func colorName(for hex: UInt32) -> String {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        let maxC = max(r, g, b), minC = min(r, g, b)
        let delta = maxC - minC
        if maxC < 0.22 { return "Black" }
        if delta < 0.12 { return maxC > 0.7 ? "White" : "Gray" }
        var hue = 0.0
        if maxC == r { hue = 60 * (((g - b) / delta).truncatingRemainder(dividingBy: 6)) }
        else if maxC == g { hue = 60 * ((b - r) / delta + 2) }
        else { hue = 60 * ((r - g) / delta + 4) }
        if hue < 0 { hue += 360 }
        switch hue {
        case 0..<20, 340...360: return "Red"
        case 20..<45: return "Orange"
        case 45..<75: return "Yellow"
        case 75..<165: return "Green"
        case 165..<255: return "Blue"
        case 255..<310: return "Purple"
        default: return "Pink"
        }
    }
}

struct WallScannerView: View {
    /// When set, updates this existing route's wall photo and detected holds instead of creating a new route.
    var targetRoute: Route? = nil
    /// Pre-captured or pre-picked wall photo (e.g. from CaptureView Photo mode) — auto-detects holds on open.
    var initialImage: UIImage? = nil
    /// Optional custom save handler; if nil, saves directly into SwiftData via `DataStore`.
    var onSave: ((UIImage, [ScannedHold], String, String) -> Void)? = nil

    enum CanvasTool: String, CaseIterable, Identifiable {
        case toggle = "Toggle"
        case addHold = "+ Add"
        case erase = "Erase"
        case calibrateScale = "Scale"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Gym.sortOrder) private var gyms: [Gym]
    @AppStorage("scanWallEndpoint") private var scanEndpoint = ""

    @State private var selectedItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var wallImage: UIImage?
    @State private var quality: CaptureQualityReport?
    @State private var holds: [ScannedHold] = []
    @State private var clusters: [CandidateCluster] = []
    @State private var activeClusterId: String?
    @State private var tool: CanvasTool = .addHold
    @State private var scanning = false
    @State private var routeName = "New Scanned Route"
    @State private var grade = "V4"
    @State private var selectedGymID: PersistentIdentifier?

    // T-nut / wall reference scaling
    @State private var scalePointA: NormPoint?
    @State private var scalePointB: NormPoint?
    @State private var scaleKnownCm: Double = WallScaleReference.standardTNutCm
    @State private var autoGenerateSteps = true
    @State private var didInitialize = false
    @State private var detectionSourceLabel: String?
    @State private var showFullScreen = false
    @State private var rejectedPoints: [NormPoint] = []
    @State private var exportedYOLOURL: URL?
    @State private var spotlight = true
    @State private var showSequenceOverlay = false
    @State private var highlightedHoldId: String?
    @State private var inspectingHold: ScannedHold?
    @State private var holdCropCache: [String: UIImage] = [:]
    @State private var holdsUndoStack: [[ScannedHold]] = []
    @State private var erasedInCurrentSwipe = 0
    @State private var showAISetupSheet = false

    private var scaleRef: WallScaleReference? {
        guard let a = scalePointA, let b = scalePointB else { return nil }
        return WallScaleReference(pointA: a, pointB: b, knownDistanceCm: scaleKnownCm)
    }

    private var spatialSummary: RouteSpatialSummary {
        RouteSpatialAnalyzer.analyze(holds: holds, cmPerNormUnit: scaleRef?.cmPerNormUnit)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let quality {
                    qualityBanner(quality)
                }

                // Wall Canvas with Manual Tap-to-Add / Tap-to-Toggle, Spatial Path Overlay, & T-Nut Scale Ruler
                wallCanvas

                // Front-and-center manual editing + T-nut calibration tool picker
                if wallImage != nil {
                    Picker("Tool", selection: $tool) {
                        ForEach(CanvasTool.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if tool == .calibrateScale {
                        scaleCalibrationBar
                    } else if tool == .erase {
                        massEraseBar
                    }
                }

                // Photo & AI Scan Controls (Crux-style: AI pre-cuts holds invisibly when server/model configured)
                HStack(spacing: 10) {
                    PhotosPicker(selection: $selectedItem, matching: .images) {
                        Text("Pick Photo")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))

                    Button {
                        if RoboflowHoldScanner.activeEngine.isRealAI {
                            Task { await runAIPreCut() }
                        } else {
                            showAISetupSheet = true
                        }
                    } label: {
                        Label(scanning ? "AI Scanning…" : "AI Scan", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(PrimaryButtonStyle(compact: true))
                    .disabled(wallImage == nil || scanning)

                    if !holds.isEmpty {
                        Button("Clear") {
                            clearAllHolds()
                        }
                        .buttonStyle(OutlineButtonStyle(compact: true))
                    }
                }

                // Candidate Route Switcher (CIELAB clustered routes)
                if !clusters.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(clusters) { c in
                                Button {
                                    selectCluster(c)
                                } label: {
                                    ChipLabel(
                                        text: "\(c.name) · \(c.estimatedGrade)",
                                        selected: activeClusterId == c.id,
                                        dot: Color(hex: c.colorHex)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // Scanned Holds Close-Up Verification Strip (zoomed thumbnail of every active hold)
                if let wallImage, !spatialSummary.orderedHolds.isEmpty {
                    scannedHoldCloseUpsCard(wallImage: wallImage)
                }

                // Spatial & Sequence Features Card (hold spacing, directions, calibrated reach)
                if !spatialSummary.orderedHolds.isEmpty {
                    spatialCard
                }

                // Save Verified Scan
                if let wallImage {
                    saveCard(image: wallImage)
                }
            }
            .padding(16)
        }
        .background(Color.paper.ignoresSafeArea())
        .navigationTitle("Wall Scanner")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !didInitialize else { return }
            didInitialize = true
            if let targetRoute {
                routeName = targetRoute.name
                grade = targetRoute.grade
                selectedGymID = targetRoute.gym?.persistentModelID ?? gyms.first?.persistentModelID
            } else if selectedGymID == nil {
                selectedGymID = gyms.first?.persistentModelID
            }
            if let initialImage {
                loadWallImage(initialImage)
            } else if let targetRoute, let existing = await MediaFiles.loadPhoto(targetRoute.photoFileName, maxPixel: 1400) {
                loadWallImage(existing)
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker(mode: .photo, onPhoto: { ui in loadWallImage(ui) })
                .ignoresSafeArea()
        }
        .sheet(isPresented: $showAISetupSheet) {
            VisionAIQuickSetupSheet {
                Task { await runAIPreCut() }
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $showFullScreen) {
            if let wallImage {
                WallScannerFullScreenView(
                    image: wallImage,
                    holds: $holds,
                    clusters: clusters,
                    activeClusterId: $activeClusterId,
                    tool: $tool,
                    scalePointA: $scalePointA,
                    scalePointB: $scalePointB,
                    scaleKnownCm: $scaleKnownCm,
                    spotlight: $spotlight,
                    scanning: scanning,
                    canUndo: !holdsUndoStack.isEmpty,
                    onTapCanvas: { handleCanvasTap(at: $0) },
                    onEraseBegin: { beginEraseSwipe() },
                    onEraseDrag: { eraseHolds(near: $0) },
                    onEraseEnd: { endEraseSwipe() },
                    onUndo: { undoHolds() },
                    onClearActive: { clearActiveHolds() },
                    onDeleteInactive: { deleteInactiveHolds() },
                    onSelectCluster: { selectCluster($0) },
                    onRescan: { Task { await runHoldScan() } },
                    onSave: {
                        showFullScreen = false
                        saveRoute(image: wallImage)
                    }
                )
            }
        }
        .sheet(item: $inspectingHold) { hold in
            if let wallImage {
                ScannedHoldCloseUpInspector(
                    hold: hold,
                    crop: cropImage(for: hold, in: wallImage),
                    onUpdateType: { newType in
                        if let idx = holds.firstIndex(where: { $0.id == hold.id }) {
                            holds[idx].holdType = newType
                        }
                    },
                    onToggleStart: {
                        if let idx = holds.firstIndex(where: { $0.id == hold.id }) {
                            holds[idx].isStartCandidate.toggle()
                        }
                    },
                    onRemove: {
                        if let idx = holds.firstIndex(where: { $0.id == hold.id }) {
                            holds[idx].inActiveRoute = false
                            rejectedPoints.append(NormPoint(x: hold.x, y: hold.y))
                        }
                        if highlightedHoldId == hold.id { highlightedHoldId = nil }
                    }
                )
                .presentationDetents([.medium])
            }
        }
        .onChange(of: selectedItem) { _, newItem in
            Task {
                if let data = try? await newItem?.loadTransferable(type: Data.self), let ui = UIImage(data: data) {
                    loadWallImage(ui)
                }
            }
        }
    }

    // MARK: - Subviews

    private func qualityBanner(_ quality: CaptureQualityReport) -> some View {
        HStack(spacing: 12) {
            Image(systemName: quality.isCrisp && quality.isBalanced ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(quality.isCrisp && quality.isBalanced ? Color.sbGreen : Color.gold)
            VStack(alignment: .leading, spacing: 2) {
                Text("Capture Guidance").font(.subheadline.weight(.bold)).foregroundStyle(Color.ink)
                Text(quality.message).font(.caption).foregroundStyle(Color.muted)
            }
            Spacer()
            Text("Sharp \(quality.sharpnessScore)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.muted)
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.line, lineWidth: 1))
    }

    private var wallCanvas: some View {
        ZStack {
            if let wallImage {
                WallHoldCanvas(
                    image: wallImage,
                    holds: holds,
                    orderedHolds: spatialSummary.orderedHolds,
                    scalePointA: scalePointA,
                    scalePointB: scalePointB,
                    scaleKnownCm: scaleKnownCm,
                    spotlight: spotlight,
                    showSequenceOverlay: showSequenceOverlay,
                    highlightedHoldId: highlightedHoldId,
                    eraseMode: tool == .erase,
                    onTapPoint: { pt in
                        if tool == .toggle {
                            toggleHold(near: pt)
                        } else {
                            handleCanvasTap(at: pt)
                        }
                    },
                    onEraseBegin: { beginEraseSwipe() },
                    onEraseDrag: { eraseHolds(near: $0) },
                    onEraseEnd: { endEraseSwipe() }
                )
                .frame(height: 360)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if !holds.filter(\.inActiveRoute).isEmpty {
                        HStack(spacing: 6) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) { spotlight.toggle() }
                            } label: {
                                Label(spotlight ? "Dimmed" : "Full Wall", systemImage: spotlight ? "sun.max.fill" : "sun.max")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(spotlight ? Color.ink : .white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(spotlight ? Color.lime : Color.black.opacity(0.65), in: Capsule())
                            }
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) { showSequenceOverlay.toggle() }
                            } label: {
                                Label(showSequenceOverlay ? "#" : "Clean", systemImage: showSequenceOverlay ? "number" : "sparkles")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(showSequenceOverlay ? Color.ink : .white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(showSequenceOverlay ? Color.lime : Color.black.opacity(0.65), in: Capsule())
                            }
                        }
                        .padding(10)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Button { showFullScreen = true } label: {
                        Label("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color.black.opacity(0.65), in: Capsule())
                    }
                    .padding(10)
                    .accessibilityLabel("Open wall scanner full screen")
                }
                .overlay(alignment: .bottomLeading) {
                    if !holds.isEmpty {
                        Text("\(holds.filter(\.inActiveRoute).count) active · \(holds.count) scanned")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.65), in: Capsule())
                            .padding(10)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    PhotosPicker(selection: $selectedItem, matching: .images) {
                        VStack(spacing: 10) {
                            Image(systemName: "camera.viewfinder").font(.largeTitle)
                            Text("Select or Shoot Wall Photo").font(.headline)
                            Text("Stand square-on so holds aren't squashed")
                                .font(.caption).foregroundStyle(Color.muted)
                        }
                        .foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, minHeight: 220)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 18))
                        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.line, style: StrokeStyle(lineWidth: 1, dash: [6])))
                    }
                    if CameraPicker.isAvailable {
                        Button { showCamera = true } label: {
                            Label("Shoot with Camera", systemImage: "camera.fill")
                        }
                        .buttonStyle(OutlineButtonStyle(compact: true))
                    }
                }
            }
        }
    }

    private var massEraseBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "eraser.fill").foregroundStyle(Color.coral)
                Text("Swipe across holds on the photo to mass-delete")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.ink)
                Spacer()
                Button { undoHolds() } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(holdsUndoStack.isEmpty ? Color.muted : Color.ink)
                }
                .disabled(holdsUndoStack.isEmpty)
            }
            HStack(spacing: 8) {
                Button("Delete Other Colors") { deleteInactiveHolds() }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.paper, in: Capsule())
                    .buttonStyle(.plain)

                Button("Clear Active Holds") { clearActiveHolds() }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.coral, in: Capsule())
                    .buttonStyle(.plain)

                Button("Clear All") { clearAllHolds() }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.danger)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.paper, in: Capsule())
                    .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.coral.opacity(0.45), lineWidth: 1))
    }

    private var scaleCalibrationBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(scalePointA == nil ? "Tap 1st T-nut on wall" : (scalePointB == nil ? "Tap adjacent T-nut" : "Scale calibrated ✓"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.ink)
                Spacer()
                if scalePointA != nil {
                    Button("Reset") { scalePointA = nil; scalePointB = nil }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.danger)
                }
            }
            HStack(spacing: 6) {
                Text("Spacing:").font(.caption).foregroundStyle(Color.muted)
                ForEach(WallScaleReference.presetsCm, id: \.self) { cm in
                    Button { scaleKnownCm = cm } label: {
                        Text("\(Int(cm)) cm")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(scaleKnownCm == cm ? Color.ink : Color.muted)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(scaleKnownCm == cm ? Color.lime : Color.paper, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.line, lineWidth: 1))
    }

    private func cropImage(for hold: ScannedHold, in wallImage: UIImage) -> UIImage? {
        if let cached = holdCropCache[hold.id] { return cached }
        return HoldCropper.cropCloseUp(from: wallImage, hold: hold, paddingFactor: 2.1)
    }

    private func scannedHoldCloseUpsCard(wallImage: UIImage) -> some View {
        let ordered = spatialSummary.orderedHolds
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Eyebrow("Verify scanned holds")
                    Text("Hold close-ups (\(ordered.count))").font(.headline).foregroundStyle(Color.ink)
                }
                Spacer()
                Text("Tap to inspect · × to remove")
                    .font(.caption2)
                    .foregroundStyle(Color.muted)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(ordered.enumerated()), id: \.element.id) { idx, hold in
                        let isSelected = highlightedHoldId == hold.id
                        VStack(spacing: 5) {
                            ZStack(alignment: .topTrailing) {
                                Button {
                                    highlightedHoldId = hold.id
                                    inspectingHold = hold
                                } label: {
                                    Group {
                                        if let crop = cropImage(for: hold, in: wallImage) {
                                            Image(uiImage: crop)
                                                .resizable()
                                                .scaledToFill()
                                        } else {
                                            Color.paper
                                        }
                                    }
                                    .frame(width: 74, height: 74)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .stroke(isSelected ? Color.gold : Color.lime, lineWidth: isSelected ? 3 : 1.8)
                                    )
                                }
                                .buttonStyle(.plain)

                                Button {
                                    if let hIdx = holds.firstIndex(where: { $0.id == hold.id }) {
                                        holds[hIdx].inActiveRoute = false
                                        rejectedPoints.append(NormPoint(x: hold.x, y: hold.y))
                                        if highlightedHoldId == hold.id { highlightedHoldId = nil }
                                    }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 18))
                                        .foregroundStyle(.white, Color.coral)
                                }
                                .offset(x: 4, y: -4)
                                .accessibilityLabel("Remove hold \(idx + 1)")
                            }

                            HStack(spacing: 4) {
                                Text("#\(idx + 1)")
                                    .font(.caption2.weight(.heavy))
                                    .foregroundStyle(Color.ink)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(isSelected ? Color.gold : Color.lime, in: Capsule())
                                Text(hold.holdType)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.muted)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 82)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.line, lineWidth: 1))
        .onChange(of: holds.count) { _, _ in
            // Cache close-ups for active holds so scrolling stays instant
            for h in holds where holdCropCache[h.id] == nil {
                if let crop = HoldCropper.cropCloseUp(from: wallImage, hold: h, paddingFactor: 2.1) {
                    holdCropCache[h.id] = crop
                }
            }
        }
    }

    private var spatialCard: some View {
        let s = spatialSummary
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Eyebrow("Spatial & Sequence Features")
                Spacer()
                Text("Est. \(s.estimatedGrade)")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(Color.ink)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.lime, in: Capsule())
            }
            HStack(spacing: 8) {
                metricPill(
                    value: "\(s.orderedHolds.count)",
                    caption: "Holds"
                )
                metricPill(
                    value: s.averageMoveCm.map { "\(Int($0.rounded())) cm" } ?? "\(Int((s.averageMoveNorm * 100).rounded()))%",
                    caption: "Avg Move"
                )
                metricPill(
                    value: s.maxMoveCm.map { "\(Int($0.rounded())) cm" } ?? "\(Int((s.maxMoveNorm * 100).rounded()))%",
                    caption: "Max Reach"
                )
                metricPill(
                    value: "\(s.transitions.filter(\.isDynamicReach).count)",
                    caption: "Big Moves"
                )
            }
            if !s.transitions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(s.transitions.enumerated()), id: \.element.id) { idx, t in
                            let distLabel = t.distanceCm.map { " · \(Int($0.rounded()))cm" } ?? ""
                            Text("\(idx + 1)→\(idx + 2) \(t.direction.rawValue)\(distLabel)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.ink)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(t.isDynamicReach ? Color.gold.opacity(0.35) : Color.paper, in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.line, lineWidth: 1))
    }

    private func metricPill(value: String, caption: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.subheadline.weight(.heavy).monospacedDigit()).foregroundStyle(Color.ink)
            Text(caption).font(.caption2).foregroundStyle(Color.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
    }

    private func saveCard(image: UIImage) -> some View {
        VStack(spacing: 10) {
            TextField("Route Name", text: $routeName)
                .padding(12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line, lineWidth: 1))

            HStack(spacing: 10) {
                Picker("Grade", selection: $grade) {
                    ForEach(Grades.vGrades, id: \.self) { Text($0).tag($0) }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line, lineWidth: 1))

                if !gyms.isEmpty {
                    Picker("Gym", selection: $selectedGymID) {
                        ForEach(gyms) { gym in
                            Text(gym.chipLabel).tag(Optional(gym.persistentModelID))
                        }
                        Text("Other gym").tag(PersistentIdentifier?.none)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line, lineWidth: 1))
                }
            }

            Toggle("Auto-sequence moves & crop hold close-ups", isOn: $autoGenerateSteps)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.ink)
                .tint(.ink)
                .padding(.horizontal, 4)

            Button(targetRoute != nil
                   ? "Save to \(targetRoute!.name) (\(holds.filter(\.inActiveRoute).count) holds)"
                   : "Save Verified Route (\(holds.filter(\.inActiveRoute).count) holds)") {
                saveRoute(image: image)
            }
            .buttonStyle(DarkButtonStyle())

            if !holds.filter(\.inActiveRoute).isEmpty {
                if let url = exportedYOLOURL {
                    ShareLink(item: url) {
                        Label("Share YOLO-seg Dataset Label", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))
                } else {
                    Button {
                        exportCurrentYOLO(image: image)
                    } label: {
                        Label("Export YOLO-seg Training Labels", systemImage: "doc.badge.arrow.up")
                    }
                    .buttonStyle(OutlineButtonStyle(compact: true))
                }
            }
        }
    }

    // MARK: - Actions

    private func selectCluster(_ c: CandidateCluster) {
        activeClusterId = c.id
        if targetRoute == nil {
            routeName = c.name
            grade = c.estimatedGrade
        }
        for idx in holds.indices {
            holds[idx].inActiveRoute = c.holdIds.contains(holds[idx].id)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func toggleHold(near pt: NormPoint) {
        let unitRect = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let screenPt = CGPoint(x: pt.x * 1000, y: pt.y * 1000)
        guard let idx = holds.lastIndex(where: { hold in
            hold.contains(screenPoint: screenPt, in: unitRect, fallbackRadius: 32)
        }) else { return }
        holds[idx].inActiveRoute.toggle()
        if !holds[idx].inActiveRoute {
            rejectedPoints.append(NormPoint(x: holds[idx].x, y: holds[idx].y))
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func runGuidedMatch() async {
        guard let wallImage else { return }
        let manualSeeds = holds.filter { $0.isManual && $0.inActiveRoute }.map { NormPoint(x: $0.x, y: $0.y) }
        let activeSeeds = holds.filter(\.inActiveRoute).map { NormPoint(x: $0.x, y: $0.y) }
        let seeds = manualSeeds.isEmpty ? activeSeeds : manualSeeds
        guard !seeds.isEmpty else { return }
        scanning = true
        defer { scanning = false }

        let result = await AutoWallDetector.detectGuided(
            in: wallImage,
            seedPoints: seeds,
            rejectedPoints: rejectedPoints,
            cmPerNormUnit: scaleRef?.cmPerNormUnit
        )
        holds = result.holds
        clusters = result.clusters
        activeClusterId = result.primaryClusterId
        tool = .toggle
        Toast.show("Matched \(result.holds.count) holds from your taps")
    }

    private func exportCurrentYOLO(image: UIImage) {
        let active = holds.filter(\.inActiveRoute)
        if let url = YOLODatasetExporter.exportSingle(image: image, holds: active, routeName: routeName) {
            exportedYOLOURL = url
            Toast.show("Exported YOLO-seg labels (\(active.count) holds)")
        } else {
            Toast.show("Couldn't export YOLO-seg labels")
        }
    }

    private func pushUndoSnapshot() {
        holdsUndoStack.append(holds)
        if holdsUndoStack.count > 25 { holdsUndoStack.removeFirst() }
    }

    private func undoHolds() {
        guard let prev = holdsUndoStack.popLast() else { return }
        holds = prev
        Toast.show("Undid hold edit")
    }

    private func beginEraseSwipe() {
        pushUndoSnapshot()
        erasedInCurrentSwipe = 0
    }

    /// Sweeps away every hold within the eraser brush radius (~0.055 normalized units).
    private func eraseHolds(near pt: NormPoint) {
        let brushRadius = 0.058
        var removedCount = 0
        holds.removeAll { hold in
            let hit = hypot(hold.x - pt.x, hold.y - pt.y) <= max(brushRadius, max(hold.w, hold.h) * 0.6)
            if hit {
                rejectedPoints.append(NormPoint(x: hold.x, y: hold.y))
                if highlightedHoldId == hold.id { highlightedHoldId = nil }
                removedCount += 1
            }
            return hit
        }
        if removedCount > 0 {
            erasedInCurrentSwipe += removedCount
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func endEraseSwipe() {
        if erasedInCurrentSwipe == 0 {
            // Nothing was erased during this drag; pop unused undo snapshot
            _ = holdsUndoStack.popLast()
        } else {
            Toast.show("Removed \(erasedInCurrentSwipe) \(erasedInCurrentSwipe == 1 ? "hold" : "holds")")
        }
        erasedInCurrentSwipe = 0
    }

    private func deleteInactiveHolds() {
        let count = holds.filter { !$0.inActiveRoute }.count
        guard count > 0 else { return }
        pushUndoSnapshot()
        for h in holds where !h.inActiveRoute {
            rejectedPoints.append(NormPoint(x: h.x, y: h.y))
        }
        holds.removeAll { !$0.inActiveRoute }
        Toast.show("Deleted \(count) other-color holds")
    }

    private func clearActiveHolds() {
        let count = holds.filter(\.inActiveRoute).count
        guard count > 0 else { return }
        pushUndoSnapshot()
        for h in holds where h.inActiveRoute {
            rejectedPoints.append(NormPoint(x: h.x, y: h.y))
        }
        holds.removeAll { $0.inActiveRoute }
        highlightedHoldId = nil
        Toast.show("Cleared \(count) active holds")
    }

    private func clearAllHolds() {
        guard !holds.isEmpty else { return }
        pushUndoSnapshot()
        holds.removeAll()
        clusters.removeAll()
        activeClusterId = nil
        highlightedHoldId = nil
        Toast.show("Cleared all holds")
    }

    private func handleCanvasTap(at pt: NormPoint) {
        switch tool {
        case .addHold:
            pushUndoSnapshot()
            let added: ScannedHold
            if let wallImage {
                added = AutoWallDetector.segmentSingleHold(in: wallImage, at: pt, role: .hand)
            } else {
                added = ScannedHold(
                    id: "manual-\(UUID().uuidString.prefix(6))",
                    x: pt.x, y: pt.y, w: 0.055, h: 0.055,
                    colorName: "Custom", colorHex: 0xD9FF52,
                    holdType: "Crimp", confidence: 1.0,
                    isManual: true, inActiveRoute: true
                )
            }
            holds.append(added)
            recluster()
            if targetRoute == nil { grade = spatialSummary.estimatedGrade }
            Toast.show(added.contour != nil ? "Hold outlined ✓" : "Hold added")
        case .erase:
            beginEraseSwipe()
            eraseHolds(near: pt)
            endEraseSwipe()
        case .calibrateScale:
            if scalePointA == nil || scalePointB != nil {
                scalePointA = pt
                scalePointB = nil
            } else {
                scalePointB = pt
                if let cmScale = scaleRef?.cmPerNormUnit {
                    Toast.show("Scale calibrated (\(Int(cmScale.rounded())) cm/wall)")
                    recluster()
                }
            }
        case .toggle:
            toggleHold(near: pt)
        }
    }

    private func loadWallImage(_ ui: UIImage) {
        wallImage = ui.normalizedUpImage()
        quality = WallImageQualityChecker.analyze(ui)
        holds = []
        clusters = []
        activeClusterId = nil
        scalePointA = nil
        scalePointB = nil
        highlightedHoldId = nil
        holdCropCache = [:]
        rejectedPoints = []
        exportedYOLOURL = nil
        tool = .addHold
        if RoboflowHoldScanner.activeEngine.isRealAI {
            Task { await runAIPreCut() }
        } else {
            Toast.show("Tap AI Scan to connect your vision server, or tap holds directly")
        }
    }

    private func runAIPreCut() async {
        guard let wallImage else { return }
        scanning = true
        defer { scanning = false }
        let res = await AutoWallDetector.scanWallAIOnly(in: wallImage, remoteEndpoint: scanEndpoint)
        if let err = res.errorMessage, res.holds.isEmpty {
            Toast.show(err)
            return
        }
        guard !res.holds.isEmpty else {
            Toast.show("AI scan found 0 holds")
            return
        }
        pushUndoSnapshot()
        holds = res.holds
        tool = .toggle
        detectionSourceLabel = res.modelName ?? res.engine.rawValue
        if let warn = res.errorMessage {
            Toast.show(warn)
        } else {
            Toast.show("\(detectionSourceLabel ?? "AI") mapped \(res.holds.count) holds — tap any hold to select")
        }
    }

    private func recluster() {
        guard let wallImage, !holds.isEmpty else { return }
        let (colored, foundClusters) = HoldColorClusterer.cluster(
            holds: holds,
            in: wallImage,
            cmPerNormUnit: scaleRef?.cmPerNormUnit
        )
        holds = colored
        clusters = foundClusters
    }

    private func saveRoute(image: UIImage) {
        let activeHolds = holds.filter(\.inActiveRoute)
        if let onSave {
            onSave(image, activeHolds, routeName, grade)
            dismiss()
            return
        }
        let gym = gyms.first { $0.persistentModelID == selectedGymID }
        let suggested = autoGenerateSteps ? RouteSpatialAnalyzer.suggestedSteps(from: spatialSummary) : []
        let cmScale = scaleRef?.cmPerNormUnit
        Task {
            if let targetRoute {
                _ = await DataStore.applyScannedPhoto(
                    image,
                    holds: activeHolds,
                    steps: suggested,
                    cmPerNormUnit: cmScale,
                    on: targetRoute,
                    in: ctx
                )
            } else {
                _ = await DataStore.saveScannedRoute(
                    image: image,
                    holds: activeHolds,
                    steps: suggested,
                    cmPerNormUnit: cmScale,
                    name: routeName,
                    grade: grade,
                    gym: gym,
                    in: ctx
                )
            }
            dismiss()
        }
    }

    /// Auto-detects holds using `AutoWallDetector` (Core ML YOLO -> `/api/scan-wall` -> offline CIELAB wall-contrast detector).
    private func runHoldScan() async {
        guard let wallImage else { return }
        scanning = true
        defer { scanning = false }

        let result = await AutoWallDetector.detect(
            in: wallImage,
            cmPerNormUnit: scaleRef?.cmPerNormUnit,
            remoteEndpoint: scanEndpoint
        )
        self.quality = result.quality
        self.holds = result.holds
        self.clusters = result.clusters
        self.activeClusterId = result.primaryClusterId
        self.detectionSourceLabel = result.source.rawValue
        if let primary = result.clusters.first {
            if targetRoute == nil {
                self.routeName = primary.name
                self.grade = primary.estimatedGrade
            }
        }
        if result.holds.isEmpty {
            self.tool = .addHold
            Toast.show("No holds spotted automatically — tap the wall to drop holds manually")
        } else {
            self.tool = .toggle
            Toast.show("Auto-detected \(result.holds.count) holds across \(result.clusters.count) color groups")
        }
    }
}
