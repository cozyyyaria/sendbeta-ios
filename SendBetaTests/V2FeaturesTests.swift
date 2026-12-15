import XCTest
import UIKit
import SwiftData
@testable import SendBeta

final class V2FeaturesTests: XCTestCase {

    // MARK: - Shared-Hold Sequencing & Hold Close-Up

    func testSharedHoldMultipleStepsRoundTrip() {
        let hold = ScannedHold(
            id: "h-1", x: 0.45, y: 0.35, w: 0.08, h: 0.08,
            colorName: "Yellow", colorHex: 0xFFE600, holdType: "Crimp", confidence: 0.94
        )
        let step1 = BetaStep(stepNumber: 1, holdId: "h-1", limb: .lh, gripType: .crimp, note: "Thumb catch")
        let step5 = BetaStep(stepNumber: 5, holdId: "h-1", limb: .lf, gripType: .heelHook, note: "High heel")
        var payload = RouteBetaPayload(holds: [hold], steps: [step5, step1])

        let json = payload.encode()
        XCTAssertNotNil(json)
        let decoded = RouteBetaPayload.decode(json)
        XCTAssertEqual(decoded.holds.count, 1)
        XCTAssertEqual(decoded.steps(for: "h-1").map(\.shortBadge), ["1:LH", "5:LF"])

        payload.renumberSteps()
        XCTAssertEqual(payload.steps.map(\.stepNumber), [1, 2])
    }

    func testHoldCropperCropsSquareCloseUp() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300))
        let img = renderer.image { ctx in
            UIColor.darkGray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            UIColor.yellow.setFill()
            ctx.fill(CGRect(x: 180, y: 120, width: 40, height: 40))
        }
        let hold = ScannedHold(
            id: "h-1", x: 0.5, y: 0.46, w: 0.1, h: 0.13,
            colorName: "Yellow", colorHex: 0xFFE600, holdType: "Jug", confidence: 0.9
        )
        let crop = HoldCropper.cropCloseUp(from: img, hold: hold)
        XCTAssertNotNil(crop)
        XCTAssertGreaterThan(crop?.cgImage?.width ?? 0, 20)
    }

    // MARK: - Single Climber Tracker

    func testSingleClimberIoUAndPaddedROI() {
        let a = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        let b = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        XCTAssertEqual(SingleClimberTracker.iou(a, b), 1.0, accuracy: 1e-6)

        let disjoint = CGRect(x: 0.7, y: 0.7, width: 0.2, height: 0.2)
        XCTAssertEqual(SingleClimberTracker.iou(a, disjoint), 0.0, accuracy: 1e-6)

        let roi = SingleClimberTracker.paddedROI(CGRect(x: 0.02, y: 0.02, width: 0.2, height: 0.2), pad: 0.15)
        XCTAssertGreaterThanOrEqual(roi.minX, 0)
        XCTAssertGreaterThanOrEqual(roi.minY, 0)
        XCTAssertLessThanOrEqual(roi.maxX, 1)
        XCTAssertLessThanOrEqual(roi.maxY, 1)
    }

    func testSingleClimberTracksLockedTargetOverBackgroundClimber() {
        let locked = ClimberBox(id: "c0", visionRect: CGRect(x: 0.1, y: 0.2, width: 0.25, height: 0.5))
        let movedLocked = ClimberBox(id: "c1", visionRect: CGRect(x: 0.12, y: 0.22, width: 0.25, height: 0.5))
        let background = ClimberBox(id: "c2", visionRect: CGRect(x: 0.65, y: 0.1, width: 0.3, height: 0.6))

        let tracked = SingleClimberTracker.trackLockedBox(
            previousVisionBox: locked.visionRect,
            candidates: [background, movedLocked]
        )
        XCTAssertEqual(tracked, movedLocked.visionRect)
    }

    // MARK: - Contextual Coaching & 3-Condition Fall Verification

    private func pose(hy: Double, bentArms: Bool = false, ankleOffsetY: Double = 0.22, wristOffsetY: Double = -0.22) -> PoseLandmarks {
        var lm: PoseLandmarks = [
            .leftHip: NormPoint(x: 0.46, y: hy),
            .rightHip: NormPoint(x: 0.54, y: hy),
            .leftShoulder: NormPoint(x: 0.44, y: hy - 0.18),
            .rightShoulder: NormPoint(x: 0.56, y: hy - 0.18),
            .leftAnkle: NormPoint(x: 0.44, y: hy + ankleOffsetY),
            .rightAnkle: NormPoint(x: 0.56, y: hy + ankleOffsetY),
        ]
        if bentArms {
            lm[.leftElbow] = NormPoint(x: 0.34, y: hy - 0.18)
            lm[.rightElbow] = NormPoint(x: 0.66, y: hy - 0.18)
            lm[.leftWrist] = NormPoint(x: 0.34, y: hy - 0.28)
            lm[.rightWrist] = NormPoint(x: 0.66, y: hy - 0.28)
        } else {
            lm[.leftElbow] = NormPoint(x: 0.44, y: hy - 0.28)
            lm[.rightElbow] = NormPoint(x: 0.56, y: hy - 0.28)
            lm[.leftWrist] = NormPoint(x: 0.44, y: hy + wristOffsetY - 0.16)
            lm[.rightWrist] = NormPoint(x: 0.56, y: hy + wristOffsetY - 0.16)
        }
        return lm
    }

    func testActivePullsAreNotPenalizedAsIdleBentArmTime() {
        // Rising steadily at ~0.12/s with bent arms -> active pulling, NOT idle bent-arm pause
        let frames = (0..<25).map { i in
            PoseFrame(timeMs: i * 100, landmarks: pose(hy: 0.8 - Double(i) * 0.015, bentArms: true))
        }
        let report = ContextualCoachingReport.analyze(frames: frames, aspect: 1.0)
        XCTAssertEqual(report.idleBentArmSeconds, 0, accuracy: 1e-6)
        XCTAssertEqual(report.bentArmPauseCount, 0)
    }

    func testStationaryBentArmPauseIsFlagged() {
        // Completely stationary hips for 2.4s with bent elbows -> flagged as idle bent-arm time
        let frames = (0..<25).map { i in
            PoseFrame(timeMs: i * 100, landmarks: pose(hy: 0.6, bentArms: true))
        }
        let report = ContextualCoachingReport.analyze(frames: frames, aspect: 1.0)
        XCTAssertGreaterThanOrEqual(report.idleBentArmSeconds, 1.5)
        XCTAssertEqual(report.bentArmPauseCount, 1)
    }

    func testVerifiedFallRequiresAllThreeConditions() {
        // Controlled down-climb: hips move down slowly and wrists stay anchored -> NO fall
        let downClimb = (0..<12).map { i -> PoseFrame in
            var lm = pose(hy: 0.4 + Double(i) * 0.03)
            lm[.leftWrist] = NormPoint(x: 0.44, y: 0.25) // anchored hand
            lm[.rightWrist] = NormPoint(x: 0.56, y: 0.25)
            return PoseFrame(timeMs: i * 150, landmarks: lm)
        }
        XCTAssertNil(ContextualCoachingReport.detectVerifiedFall(frames: downClimb).fallTimeMs)

        // True fall: all 4 limbs detach downward together with accelerating hips into mat zone (>= 0.72)
        let ys = [0.35, 0.35, 0.36, 0.42, 0.55, 0.75]
        let trueFall = ys.enumerated().map { idx, y in
            PoseFrame(timeMs: idx * 150, landmarks: pose(hy: y))
        }
        let result = ContextualCoachingReport.detectVerifiedFall(frames: trueFall)
        XCTAssertNotNil(result.fallTimeMs)
        XCTAssertTrue(result.simultaneousDetachment)
        XCTAssertTrue(result.sustainedDownwardAccel)
        XCTAssertTrue(result.matZoneTermination)
    }

    // MARK: - Wall Scanner Quality & CIELAB

    func testWallQualityDetectsBlurryBlankFrame() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 240))
        let flat = renderer.image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        }
        let report = WallImageQualityChecker.analyze(flat)
        XCTAssertFalse(report.isCrisp)
        XCTAssertEqual(report.sharpnessScore, 0)
    }

    func testCIELABDistanceSeparatesDistinctHoldColors() {
        let red = HoldColorClusterer.rgbToLab(r: 0.9, g: 0.1, b: 0.1)
        let blue = HoldColorClusterer.rgbToLab(r: 0.1, g: 0.2, b: 0.9)
        let nearRed = HoldColorClusterer.rgbToLab(r: 0.85, g: 0.12, b: 0.12)
        XCTAssertLessThan(HoldColorClusterer.deltaE(red, nearRed), 10)
        XCTAssertGreaterThan(HoldColorClusterer.deltaE(red, blue), 50)
    }

    // MARK: - SwiftData V2 Container Smoke Test

    @MainActor
    func testV2ContainerSupportsTrainingLogAndClimberProfile() throws {
        let container = try SendBetaStore.makeContainer(inMemory: true)
        let ctx = container.mainContext

        let log = TrainingLog(
            category: "hangboard",
            title: "7s/3s Repeaters — 20mm",
            protocolName: "7s hang / 3s rest × 6",
            edgeDepthMm: 20,
            gripType: "Half-Crimp",
            addedWeightLbs: 10,
            setsCompleted: 4,
            totalHangSeconds: 168,
            rpe: 8
        )
        let profile = ClimberProfile(displayName: "Ariana", handle: "cozyyyaria", homeCity: "Vancouver, BC", homeGymName: "The Hive")
        ctx.insert(log)
        ctx.insert(profile)
        try ctx.save()

        let fetchedLogs = try ctx.fetch(FetchDescriptor<TrainingLog>())
        let fetchedProfiles = try ctx.fetch(FetchDescriptor<ClimberProfile>())
        XCTAssertEqual(fetchedLogs.count, 1)
        XCTAssertEqual(fetchedProfiles.first?.homeCity, "Vancouver, BC")
    }

    // MARK: - Tripod Continuous Session Detector

    func testTripodDetectorStopsAndLogsFall() {
        var detector = TripodAttemptDetector()
        // Climb up from hip y = 0.72 to 0.35, then fall suddenly to 0.78
        let ys = [0.72, 0.65, 0.58, 0.50, 0.42, 0.36, 0.36, 0.44, 0.58, 0.78, 0.78, 0.78, 0.78, 0.78, 0.78]
        var stopReason: TripodStopReason?
        for (idx, y) in ys.enumerated() {
            if let reason = detector.ingest(PoseFrame(timeMs: idx * 200, landmarks: pose(hy: y))) {
                stopReason = reason
                break
            }
        }
        guard case .fallDetected = stopReason else {
            return XCTFail("Expected .fallDetected stop reason, got \(String(describing: stopReason))")
        }
        let verdict = detector.finalizeOutcome(reason: stopReason!)
        XCTAssertEqual(verdict.outcome, .fell)
        XCTAssertNotNil(detector.fallDetectedAtMs)
    }

    func testTripodDetectorStopsAndLogsSendAtFinishHold() {
        let finishTarget = NormPoint(x: 0.50, y: 0.20)
        var detector = TripodAttemptDetector(finishHoldTarget: finishTarget)
        var stopReason: TripodStopReason?

        // Climb up and match both hands near (0.50, 0.20) for 1.4s, then start descending
        for i in 0..<25 {
            let t = i * 200
            let hy: Double
            let lw: NormPoint
            let rw: NormPoint
            if i < 4 {
                hy = 0.75 - Double(i) * 0.08
                lw = NormPoint(x: 0.44, y: hy - 0.22)
                rw = NormPoint(x: 0.56, y: hy - 0.22)
            } else if i < 13 {
                hy = 0.44
                lw = NormPoint(x: 0.48, y: 0.21)
                rw = NormPoint(x: 0.52, y: 0.20)
            } else {
                hy = min(0.75, 0.44 + Double(i - 12) * 0.06)
                lw = NormPoint(x: 0.45, y: hy - 0.18)
                rw = NormPoint(x: 0.55, y: hy - 0.18)
            }
            var lm = pose(hy: hy)
            lm[.leftWrist] = lw
            lm[.rightWrist] = rw
            if let reason = detector.ingest(PoseFrame(timeMs: t, landmarks: lm)) {
                stopReason = reason
                break
            }
        }
        guard case .sendDetected = stopReason else {
            return XCTFail("Expected .sendDetected stop reason, got \(String(describing: stopReason))")
        }
        let verdict = detector.finalizeOutcome(reason: stopReason!)
        XCTAssertEqual(verdict.outcome, .sent)
        XCTAssertNotNil(detector.sendConfirmedAtMs)
    }

    func testTripodDetectorAutoTopZoneSendWithoutExplicitTarget() {
        var detector = TripodAttemptDetector(finishHoldTarget: nil)
        var stopReason: TripodStopReason?

        // Climb up so hands control the upper wall (y <= 0.18) steadily for >= 1.4s, then climb down
        for i in 0..<28 {
            let t = i * 200
            let hy: Double
            if i < 5 {
                hy = 0.75 - Double(i) * 0.08
            } else if i < 15 {
                hy = 0.40
            } else {
                hy = min(0.76, 0.40 + Double(i - 14) * 0.06)
            }
            var lm = pose(hy: hy)
            if i >= 5 && i < 15 {
                lm[.leftWrist] = NormPoint(x: 0.46, y: 0.14)
                lm[.rightWrist] = NormPoint(x: 0.54, y: 0.15)
            }
            if let reason = detector.ingest(PoseFrame(timeMs: t, landmarks: lm)) {
                stopReason = reason
                break
            }
        }
        guard case .sendDetected = stopReason else {
            return XCTFail("Expected auto top-zone .sendDetected, got \(String(describing: stopReason))")
        }
        XCTAssertEqual(detector.finalizeOutcome(reason: stopReason!).outcome, .sent)
    }

    // MARK: - Spatial Features, T-Nut Reference Scaling & Mask Color Grouping

    func testWallScaleReferenceConvertsNormalizedDistancesToCm() {
        // Two T-nuts separated by 0.10 normalized units = 20 cm -> scale is 200 cm/unit
        let ref = WallScaleReference(
            pointA: NormPoint(x: 0.40, y: 0.50),
            pointB: NormPoint(x: 0.50, y: 0.50),
            knownDistanceCm: 20.0
        )
        XCTAssertEqual(ref.cmPerNormUnit ?? 0, 200.0, accuracy: 1e-6)
        let moveCm = ref.distanceCm(from: NormPoint(x: 0.20, y: 0.80), to: NormPoint(x: 0.20, y: 0.50))
        XCTAssertEqual(moveCm ?? 0, 60.0, accuracy: 1e-6)
    }

    func testRouteSpatialAnalyzerOrdersBottomToTopAndSuggestsSteps() {
        let hTop = ScannedHold(id: "top", x: 0.65, y: 0.18, w: 0.05, h: 0.05, colorName: "Blue", colorHex: 0x0066FF, holdType: "Jug", confidence: 0.95)
        let hStart = ScannedHold(id: "start", x: 0.35, y: 0.82, w: 0.06, h: 0.06, colorName: "Blue", colorHex: 0x0066FF, holdType: "Crimp", confidence: 0.92, isStartCandidate: true)
        let hMid = ScannedHold(id: "mid", x: 0.55, y: 0.50, w: 0.05, h: 0.05, colorName: "Blue", colorHex: 0x0066FF, holdType: "Pinch", confidence: 0.90)

        let summary = RouteSpatialAnalyzer.analyze(holds: [hTop, hStart, hMid], cmPerNormUnit: 250.0)
        XCTAssertEqual(summary.orderedHolds.map(\.id), ["start", "mid", "top"])
        XCTAssertEqual(summary.transitions.count, 2)
        XCTAssertEqual(summary.transitions[0].direction, .upRight)
        XCTAssertNotNil(summary.averageMoveCm)
        XCTAssertGreaterThan(summary.maxMoveCm ?? 0, 70)

        let steps = RouteSpatialAnalyzer.suggestedSteps(from: summary)
        XCTAssertEqual(steps.count, 3)
        XCTAssertEqual(steps.map(\.stepNumber), [1, 2, 3])
        XCTAssertEqual(steps[1].moveDirection, "Up-Right")
        XCTAssertNotNil(steps[1].reachCm)
    }

    func testHoldColorClustererFiltersChalkAndWallBackground() {
        // Draw a gray wall with two bright red holds (with white chalk spots inside) and one bright blue hold
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300))
        let wall = renderer.image { ctx in
            UIColor(red: 0.65, green: 0.64, blue: 0.62, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))

            // Red hold 1 + white chalk patch
            UIColor(red: 0.88, green: 0.12, blue: 0.12, alpha: 1).setFill()
            ctx.fill(CGRect(x: 40, y: 200, width: 40, height: 40))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 55, y: 215, width: 10, height: 10))

            // Red hold 2
            UIColor(red: 0.85, green: 0.14, blue: 0.14, alpha: 1).setFill()
            ctx.fill(CGRect(x: 100, y: 100, width: 40, height: 40))

            // Blue hold
            UIColor(red: 0.10, green: 0.30, blue: 0.90, alpha: 1).setFill()
            ctx.fill(CGRect(x: 200, y: 150, width: 40, height: 40))
        }

        let holds = [
            ScannedHold(id: "r1", x: 60.0 / 300.0, y: 220.0 / 300.0, w: 40.0 / 300.0, h: 40.0 / 300.0, colorName: "Hold", colorHex: 0, holdType: "Jug", confidence: 0.9),
            ScannedHold(id: "r2", x: 120.0 / 300.0, y: 120.0 / 300.0, w: 40.0 / 300.0, h: 40.0 / 300.0, colorName: "Hold", colorHex: 0, holdType: "Crimp", confidence: 0.9),
            ScannedHold(id: "b1", x: 220.0 / 300.0, y: 170.0 / 300.0, w: 40.0 / 300.0, h: 40.0 / 300.0, colorName: "Hold", colorHex: 0, holdType: "Sloper", confidence: 0.9),
        ]

        let (_, clusters) = HoldColorClusterer.cluster(holds: holds, in: wall)
        XCTAssertEqual(clusters.count, 2)
        XCTAssertEqual(clusters.first?.holdIds, Set(["r1", "r2"]))
    }

    func testAutoWallDetectorFindsColorfulHoldsOffline() async {
        // Synthetic climbing wall: neutral gray panel with 3 bright orange holds, 1 bright green hold, and a white chalk smear
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300))
        let wall = renderer.image { ctx in
            UIColor(red: 0.62, green: 0.62, blue: 0.60, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))

            // White chalk smear (should be ignored)
            UIColor(white: 0.94, alpha: 1).setFill()
            ctx.fill(CGRect(x: 170, y: 120, width: 28, height: 22))

            // 3 Orange route holds
            UIColor(red: 0.95, green: 0.42, blue: 0.08, alpha: 1).setFill()
            ctx.fill(CGRect(x: 80, y: 220, width: 32, height: 28))
            ctx.fill(CGRect(x: 140, y: 150, width: 30, height: 26))
            ctx.fill(CGRect(x: 220, y: 70, width: 34, height: 28))

            // 1 Green hold
            UIColor(red: 0.12, green: 0.78, blue: 0.25, alpha: 1).setFill()
            ctx.fill(CGRect(x: 300, y: 190, width: 30, height: 26))
        }

        let result = await AutoWallDetector.detect(in: wall, remoteEndpoint: nil)
        XCTAssertGreaterThanOrEqual(result.holds.count, 4)
        XCTAssertGreaterThanOrEqual(result.clusters.count, 2)
        XCTAssertEqual(result.activeHolds.count, 3)
        XCTAssertEqual(result.source, .onDeviceColorContrast)
    }

    // MARK: - Improved Skeleton Tracking & Gap Bridging

    func testVisionBoxFromLandmarksTracksClimberAsTheyMoveUp() {
        let lm = pose(hy: 0.55, wristOffsetY: -0.10) // mid-wall pose inside [0, 1]
        guard let box = SingleClimberTracker.visionBox(from: lm) else {
            return XCTFail("Expected valid vision box from landmarks")
        }
        XCTAssertGreaterThan(box.midY, 0.35)
        let predicted = SingleClimberTracker.predictNextBox(previous: box, velocity: CGVector(dx: 0.02, dy: 0.04))
        XCTAssertGreaterThan(predicted.midY, box.midY)
    }

    func testBridgeShortGapsFillsBriefDropoutsWithoutFabricatingLongGaps() {
        let sampled = [0, 100, 200, 300, 400, 1500]
        // Missed frames at 100ms, 200ms, 300ms (span 400ms <= 500ms -> should bridge),
        // then long gap 400ms -> 1500ms (1100ms > 500ms -> should NOT bridge)
        let f0 = PoseFrame(timeMs: 0, landmarks: pose(hy: 0.80))
        let f4 = PoseFrame(timeMs: 400, landmarks: pose(hy: 0.40))
        let fEnd = PoseFrame(timeMs: 1500, landmarks: pose(hy: 0.35))

        let bridged = PoseAnalyzer.bridgeShortGaps(frames: [f0, f4, fEnd], sampledTimesMs: sampled)
        XCTAssertEqual(bridged.map(\.timeMs), [0, 100, 200, 300, 400, 1500])
        // Midpoint at 200ms should sit cleanly halfway between hip y 0.80 and 0.40 -> 0.60
        XCTAssertEqual(bridged[2].hipCenter?.y ?? 0, 0.60, accuracy: 1e-6)
    }

    @MainActor
    func testAnalyzerWallHoldTapRemovesAddsAndClearsHolds() {
        let model = AnalyzerModel()
        let h1 = ScannedHold(id: "h1", x: 0.30, y: 0.40, w: 0.06, h: 0.06, colorName: "Red", colorHex: 0xFF0000, holdType: "Jug", confidence: 0.9, inActiveRoute: true)
        let h2 = ScannedHold(id: "h2", x: 0.70, y: 0.25, w: 0.06, h: 0.06, colorName: "Blue", colorHex: 0x0000FF, holdType: "Crimp", confidence: 0.9, inActiveRoute: false)
        model.detectedWallHolds = [h1, h2]

        // Tap on h1 -> removes it
        model.handleWallHoldTap(at: NormPoint(x: 0.31, y: 0.40))
        XCTAssertFalse(model.detectedWallHolds.contains(where: { $0.id == "h1" }))

        // Tap empty wall -> adds a new manual hold
        model.handleWallHoldTap(at: NormPoint(x: 0.50, y: 0.50))
        XCTAssertTrue(model.detectedWallHolds.contains(where: { $0.isManual && abs($0.x - 0.50) < 1e-6 }))

        // Clear all detected holds
        model.clearDetectedWallHolds()
        XCTAssertTrue(model.detectedWallHolds.isEmpty)
    }

    func testAutoWallDetectorExtractsHoldContoursAndSeparatesTouchingDifferentColorHolds() async {
        // Two-tone wall (light left panel + shadowed right panel) with touching red + blue holds and a small foot chip
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 360))
        let wall = renderer.image { ctx in
            UIColor(red: 0.72, green: 0.71, blue: 0.69, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 360))
            UIColor(red: 0.45, green: 0.45, blue: 0.44, alpha: 1).setFill()
            ctx.fill(CGRect(x: 240, y: 0, width: 240, height: 360))

            // Touching Red jug + Blue jug (adjacent rectangles with zero gap)
            UIColor(red: 0.92, green: 0.10, blue: 0.10, alpha: 1).setFill()
            ctx.fill(CGRect(x: 100, y: 140, width: 42, height: 38))
            UIColor(red: 0.10, green: 0.35, blue: 0.95, alpha: 1).setFill()
            ctx.fill(CGRect(x: 142, y: 140, width: 42, height: 38))

            // Bright yellow hold on the shadowed right panel
            UIColor(red: 0.96, green: 0.85, blue: 0.08, alpha: 1).setFill()
            ctx.fill(CGRect(x: 320, y: 90, width: 36, height: 32))

            // Small yellow foot chip on the shadowed right panel
            ctx.fill(CGRect(x: 330, y: 260, width: 14, height: 12))
        }

        let result = await AutoWallDetector.detect(in: wall, remoteEndpoint: nil)
        // Should detect all 4 holds (separating the touching red and blue holds + catching the small foot chip)
        XCTAssertGreaterThanOrEqual(result.holds.count, 4)
        XCTAssertGreaterThanOrEqual(result.clusters.count, 3)

        // Every detected hold should have a reshaped polygon contour with >= 6 points and a valid Path
        for hold in result.holds {
            XCTAssertGreaterThanOrEqual(hold.contour?.count ?? 0, 6)
            let path = hold.shapePath(in: CGRect(x: 0, y: 0, width: 400, height: 300))
            XCTAssertFalse(path.isEmpty)
        }
    }

    // MARK: - Video Grip Annotations, Guided Detection & YOLO-seg Export

    func testBetaMarkerGripTypeRoundTripsAndFormatsPinLabel() {
        let markers = [
            BetaMarker(id: 1, type: .crux, point: NormPoint(x: 0.4, y: 0.3), timeMs: 3200, text: nil, gripType: .crimp),
            BetaMarker(id: 2, type: .top, point: NormPoint(x: 0.6, y: 0.1), timeMs: 8500, text: nil, gripType: .sloper),
            BetaMarker(id: 3, type: .start, point: NormPoint(x: 0.3, y: 0.8), timeMs: 0, text: nil, gripType: nil),
        ]
        XCTAssertEqual(markers[0].pinLabel, "CRUX · CRIMP")
        XCTAssertEqual(markers[1].pinLabel, "FINISH · SLOPER")
        XCTAssertEqual(markers[2].pinLabel, "START")

        let json = BetaMarker.toJSON(markers)
        XCTAssertEqual(BetaMarker.fromJSON(json), markers)
    }

    func testGuidedDetectionFindsMatchingHoldsAndIgnoresRejectedSpot() async {
        // Gray wall with 3 black holds and 1 red hold; user taps ONE black hold and rejects one of the black holds
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300))
        let wall = renderer.image { ctx in
            UIColor(red: 0.68, green: 0.68, blue: 0.66, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))

            // 3 Black holds
            UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1).setFill()
            ctx.fill(CGRect(x: 70, y: 200, width: 32, height: 30))   // seed hold (0.215, 0.716)
            ctx.fill(CGRect(x: 160, y: 120, width: 34, height: 30))  // matching hold 2 (0.442, 0.45)
            ctx.fill(CGRect(x: 260, y: 60, width: 32, height: 28))   // rejected hold (0.69, 0.246)

            // 1 Red hold (should NOT be matched when seeded on black)
            UIColor(red: 0.92, green: 0.15, blue: 0.15, alpha: 1).setFill()
            ctx.fill(CGRect(x: 310, y: 190, width: 34, height: 32))
        }

        let seed = NormPoint(x: 86.0 / 400.0, y: 215.0 / 300.0)
        let rejected = NormPoint(x: 276.0 / 400.0, y: 74.0 / 300.0)
        let result = await AutoWallDetector.detectGuided(in: wall, seedPoints: [seed], rejectedPoints: [rejected])

        XCTAssertEqual(result.holds.count, 2)
        XCTAssertTrue(result.holds.allSatisfy { ($0.contour?.count ?? 0) >= 6 })
    }

    func testYOLODatasetExporterFormatsNormalizedPolygonsAndYAML() {
        let hold = ScannedHold(
            id: "h1", x: 0.5, y: 0.4, w: 0.08, h: 0.06,
            colorName: "Yellow", colorHex: 0xFFE600, holdType: "Crimp", confidence: 0.95,
            contour: [
                NormPoint(x: 0.46, y: 0.37),
                NormPoint(x: 0.54, y: 0.37),
                NormPoint(x: 0.54, y: 0.43),
                NormPoint(x: 0.46, y: 0.43),
            ]
        )
        let label = YOLODatasetExporter.formatLabelFile(holds: [hold])
        let tokens = label.split(separator: " ")
        XCTAssertEqual(tokens.first, "1") // "crimp" -> class 1
        XCTAssertEqual(tokens.count, 1 + 4 * 2)

        let yaml = YOLODatasetExporter.formatDataYAML()
        XCTAssertTrue(yaml.contains("0: jug"))
        XCTAssertTrue(yaml.contains("1: crimp"))
    }

    @MainActor
    func testMassEraseBrushDeletesMultipleHoldsAndRecordsRejections() {
        let model = AnalyzerModel()
        model.detectedWallHolds = [
            ScannedHold(id: "a", x: 0.20, y: 0.30, w: 0.05, h: 0.05, colorName: "Red", colorHex: 0xFF0000, holdType: "Jug", confidence: 0.9, inActiveRoute: true),
            ScannedHold(id: "b", x: 0.24, y: 0.32, w: 0.05, h: 0.05, colorName: "Red", colorHex: 0xFF0000, holdType: "Crimp", confidence: 0.9, inActiveRoute: true),
            ScannedHold(id: "c", x: 0.80, y: 0.70, w: 0.05, h: 0.05, colorName: "Red", colorHex: 0xFF0000, holdType: "Sloper", confidence: 0.9, inActiveRoute: true),
        ]
        let erased = model.eraseWallHolds(near: NormPoint(x: 0.22, y: 0.31), radius: 0.06)
        XCTAssertEqual(erased, 2)
        XCTAssertEqual(model.detectedWallHolds.map(\.id), ["c"])
        XCTAssertEqual(model.rejectedHoldPoints.count, 2)
    }
}
