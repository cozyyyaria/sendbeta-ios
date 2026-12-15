import AVFoundation
import Vision
import UIKit

/// Tripod mode: the phone watches the wall and records by itself.
/// - In **Single Clip** mode: recording starts once a climber is seen and stops when they leave the frame.
/// - In **Continuous Session** mode: keeps filming attempt after attempt all session long—automatically
///   cutting and saving each attempt to the database the moment you **fall** or **send** (or step off),
///   then cooling down briefly and re-arming for your next go.
final class TripodRecorder: NSObject, @unchecked Sendable, AVCaptureVideoDataOutputSampleBufferDelegate,
                            AVCaptureAudioDataOutputSampleBufferDelegate {

    enum Phase: Equatable {
        case setup
        case unavailable(String)
        case idle               // preview only, auto mode off
        case arming(Int)        // seconds left before watching (time to walk to the wall)
        case watching           // waiting for a climber
        case recording(Date)
        case finishing
        case cooldown(Int)      // brief pause between auto-logged attempts in Continuous Session mode
    }

    /// Called on the main actor.
    var onPhase: (@MainActor (Phase) -> Void)?
    var onBodySeen: (@MainActor (Bool) -> Void)?
    var onLiveBanner: (@MainActor (String?) -> Void)?
    /// Single-clip completion callback (used when `continuousSession == false`).
    var onFinished: (@MainActor (URL?) -> Void)?
    /// Continuous-session completion callback: emits each attempt clip + detected outcome (`.sent` / `.fell`).
    var onClipCompleted: (@MainActor (TripodCompletedClip) -> Void)?

    let session = AVCaptureSession()

    // Tuning
    static let detectIntervalMs = 200          // ~5 body checks per second
    static let startAfterMs = 600              // body seen this long → start recording
    static let stopAfterMs = 2500              // body gone this long → stop
    static let maxDurationMs = 180_000         // never record more than 3 minutes
    static let sessionCooldownSec = 3          // seconds before re-arming after an auto-logged attempt

    // Everything below is only touched on [queue]
    private let queue = DispatchQueue(label: "sendbeta.tripod")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var autoMode = false
    private var continuousSession = false
    private var phase: Phase = .setup
    private var lastDetect = CMTime.zero
    private var bodySince: CMTime?
    private var lastBodySeen: CMTime?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var startTime: CMTime?
    private var lastVideoTime: CMTime = .zero
    private var outputURL: URL?
    private var clipSequence = 0
    private var detector = TripodAttemptDetector()
    private var lastBannerText: String?
    private let bodyRequest = VNDetectHumanBodyPoseRequest()

    // MARK: Setup

    func configure() {
        queue.async { [self] in
            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: camera) else {
                publish(.unavailable("No camera here (simulator?). Tripod mode needs a real iPhone."))
                return
            }
            session.beginConfiguration()
            session.sessionPreset = .hd1920x1080
            if session.canAddInput(input) { session.addInput(input) }
            if let mic = AVCaptureDevice.default(for: .audio), let micInput = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(micInput) {
                session.addInput(micInput)
                if session.canAddOutput(audioOutput) {
                    session.addOutput(audioOutput)
                    audioOutput.setSampleBufferDelegate(self, queue: queue)
                }
            }
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
            videoOutput.setSampleBufferDelegate(self, queue: queue)
            if let connection = videoOutput.connection(with: .video) {
                // Portrait frames, so the saved video is upright like the camera app's
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .standard }
            }
            session.commitConfiguration()
            session.startRunning()
            publish(.idle)
        }
    }

    func setContinuousSession(_ enabled: Bool) {
        queue.async { [self] in
            continuousSession = enabled
        }
    }

    func setFinishHoldTarget(_ point: NormPoint?) {
        queue.async { [self] in
            detector.finishHoldTarget = point
        }
    }

    func stopSession() {
        queue.async { [self] in
            autoMode = false
            continuousSession = false
            if writer != nil { finishRecording(reason: .manualStop, continueSession: false) }
            session.stopRunning()
        }
    }

    // MARK: Controls

    /// Auto mode: a short countdown (time to walk over and chalk up), then watch for a climber.
    func arm(countdown: Int = 5) {
        queue.async { [self] in
            guard writer == nil else { return }
            autoMode = true
            bodySince = nil
            countdownTick(countdown)
        }
    }

    private func countdownTick(_ left: Int) {
        guard autoMode, writer == nil else { return }
        if left <= 0 {
            publish(.watching)
            return
        }
        publish(.arming(left))
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.countdownTick(left - 1) }
    }

    private func cooldownTick(_ left: Int) {
        guard autoMode, continuousSession, writer == nil else { return }
        if left <= 0 {
            bodySince = nil
            lastBodySeen = nil
            publishBanner(nil)
            publish(.watching)
            return
        }
        publish(.cooldown(left))
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.cooldownTick(left - 1) }
    }

    func disarm() {
        queue.async { [self] in
            autoMode = false
            publishBanner(nil)
            if writer == nil { publish(.idle) }
        }
    }

    /// Manual record / stop (works with or without auto mode).
    func toggleManual() {
        queue.async { [self] in
            if writer != nil {
                if continuousSession {
                    // In continuous session mode, manual stop finishes this attempt and returns to watching
                    finishRecording(reason: .manualStop, continueSession: autoMode)
                } else {
                    autoMode = false
                    finishRecording(reason: .manualStop, continueSession: false)
                }
            } else {
                startRecording(at: lastVideoTime)
            }
        }
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOutput {
            if let audioInput, startTime != nil, audioInput.isReadyForMoreMediaData { audioInput.append(sampleBuffer) }
            return
        }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        lastVideoTime = time

        if let videoInput, writer?.status == .writing {
            if startTime == nil {
                writer?.startSession(atSourceTime: time)
                startTime = time
            }
            if videoInput.isReadyForMoreMediaData { videoInput.append(sampleBuffer) }
            if let startTime, ms(time - startTime) >= Self.maxDurationMs {
                finishRecording(reason: .maxDuration, continueSession: autoMode && continuousSession)
                return
            }
        }

        guard ms(time - lastDetect) >= Self.detectIntervalMs,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastDetect = time

        let elapsedMs = startTime.map { max(0, ms(time - $0)) } ?? 0
        let poseFrame = detectPose(pixels, timeMs: elapsedMs)
        let seen = poseFrame != nil
        Task { @MainActor [onBodySeen] in onBodySeen?(seen) }

        if seen {
            lastBodySeen = time
            if bodySince == nil { bodySince = time }
        } else {
            bodySince = nil
        }

        // Feed live pose frames into the fall/send detector while recording
        if case .recording = phase, let poseFrame {
            if let stopReason = detector.ingest(poseFrame), continuousSession {
                finishRecording(reason: stopReason, continueSession: autoMode)
                return
            }
            if continuousSession {
                if detector.sendConfirmedAtMs != nil {
                    publishBanner("Send detected ✓ — finishing clip…")
                } else if detector.fallDetectedAtMs != nil {
                    publishBanner("Fall detected — saving attempt…")
                }
            }
        }

        guard autoMode else { return }
        switch phase {
        case .watching:
            if let since = bodySince, ms(time - since) >= Self.startAfterMs { startRecording(at: time) }
        case .recording:
            let gone = lastBodySeen.map { ms(time - $0) } ?? Int.max
            if gone >= Self.stopAfterMs {
                finishRecording(reason: .climberLeftFrame, continueSession: continuousSession)
            }
        default:
            break
        }
    }

    /// Runs Vision Body Pose on one upright live camera frame and returns the most complete body's `PoseFrame`.
    private func detectPose(_ pixels: CVPixelBuffer, timeMs: Int) -> PoseFrame? {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .up)
        guard (try? handler.perform([bodyRequest])) != nil,
              let observations = bodyRequest.results else { return nil }

        var best: PoseLandmarks = [:]
        var bestScore: Float = 0
        for obs in observations {
            guard let points = try? obs.recognizedPoints(.all) else { continue }
            var landmarks: PoseLandmarks = [:]
            var score: Float = 0
            for joint in PoseJoint.allCases {
                guard let p = points[joint.visionName], p.confidence > 0.3 else { continue }
                landmarks[joint] = NormPoint(x: Double(p.location.x), y: 1 - Double(p.location.y))
                score += p.confidence
            }
            if score > bestScore {
                bestScore = score
                best = landmarks
            }
        }
        return best.count >= 6 ? PoseFrame(timeMs: timeMs, landmarks: best) : nil
    }

    // MARK: Writing

    private func startRecording(at time: CMTime) {
        guard writer == nil else { return }
        clipSequence += 1
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tripod_\(stamp)_\(clipSequence).mov")
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
        let settings = videoOutput.recommendedVideoSettingsForAssetWriter(writingTo: .mov)
            ?? [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1080, AVVideoHeightKey: 1920]
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        if writer.canAdd(video) { writer.add(video) }
        if let audioSettings = audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            audio.expectsMediaDataInRealTime = true
            if writer.canAdd(audio) {
                writer.add(audio)
                audioInput = audio
            }
        }
        guard writer.startWriting() else { return }
        self.writer = writer
        videoInput = video
        startTime = nil
        outputURL = url
        lastBodySeen = time
        detector.reset()
        publishBanner(nil)
        publish(.recording(Date()))
        Task { @MainActor in UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    private func finishRecording(reason: TripodStopReason, continueSession: Bool) {
        guard let writer, let url = outputURL else { return }
        publish(.finishing)
        let hadFrames = startTime != nil
        let durationMs = startTime.map { max(0, ms(lastVideoTime - $0)) } ?? 0
        let finalVerdict = detector.finalizeOutcome(reason: reason)
        let highPoint = detector.highPoint
        let fallTimeMs = finalVerdict.outcome == .fell ? detector.fallDetectedAtMs : nil
        let fallPoint = finalVerdict.outcome == .fell ? detector.fallPoint : nil
        let topTimeMs = finalVerdict.outcome == .sent ? detector.sendConfirmedAtMs : nil
        let topPoint = finalVerdict.outcome == .sent ? detector.sendPoint : nil
        let hipTrackJSON = detector.hipTrackJSON()
        let isContinuous = continuousSession

        videoInput?.markAsFinished()
        audioInput?.markAsFinished()
        self.writer = nil
        videoInput = nil
        audioInput = nil
        startTime = nil
        outputURL = nil
        detector.reset()
        if !continueSession { autoMode = false }

        writer.finishWriting { [weak self] in
            let ok = writer.status == .completed && hadFrames
            if !ok { try? FileManager.default.removeItem(at: url) }

            if isContinuous {
                if ok {
                    let clip = TripodCompletedClip(
                        url: url,
                        durationMs: durationMs,
                        outcome: finalVerdict.outcome,
                        stopReason: finalVerdict.reason,
                        highPoint: highPoint,
                        fallTimeMs: fallTimeMs,
                        fallPoint: fallPoint,
                        topTimeMs: topTimeMs,
                        topPoint: topPoint,
                        hipTrackJSON: hipTrackJSON
                    )
                    Task { @MainActor [weak self] in
                        UINotificationFeedbackGenerator().notificationOccurred(
                            clip.outcome == .sent ? .success : .warning
                        )
                        self?.onClipCompleted?(clip)
                    }
                }
                self?.queue.async { [weak self] in
                    guard let self else { return }
                    if continueSession && self.autoMode && self.continuousSession {
                        self.cooldownTick(Self.sessionCooldownSec)
                    } else {
                        self.publishBanner(nil)
                        self.publish(.idle)
                    }
                }
            } else {
                Task { @MainActor [weak self] in self?.onFinished?(ok ? url : nil) }
            }
        }
    }

    // MARK: Helpers

    private func publish(_ phase: Phase) {
        self.phase = phase
        Task { @MainActor [onPhase] in onPhase?(phase) }
    }

    private func publishBanner(_ text: String?) {
        guard text != lastBannerText else { return }
        lastBannerText = text
        Task { @MainActor [onLiveBanner] in onLiveBanner?(text) }
    }

    private func ms(_ t: CMTime) -> Int {
        let s = t.seconds
        return s.isFinite ? Int(s * 1000) : 0
    }
}
