import AVFoundation
import CoreImage
import Foundation
import Photos
import UIKit
import UniformTypeIdentifiers
import Vision

// MARK: - Shared Camera Enums

enum FlashSetting: String, CaseIterable {
    case auto
    case on
    case off

    var next: FlashSetting {
        switch self {
        case .auto: return .on
        case .on: return .off
        case .off: return .auto
        }
    }

    var systemImage: String {
        switch self {
        case .auto: return "bolt.badge.a.fill"
        case .on: return "bolt.fill"
        case .off: return "bolt.slash.fill"
        }
    }

    var avFlashMode: AVCaptureDevice.FlashMode {
        switch self {
        case .auto: return .auto
        case .on: return .on
        case .off: return .off
        }
    }
}

enum CameraFilter: String, CaseIterable, Identifiable {
    case original = "Original"
    case vivid = "Vivid"
    case dramatic = "Dramatic"
    case mono = "Mono"
    case silvertone = "Silvertone"
    case noir = "Noir"

    var id: String { rawValue }
}

enum PhotoStylePreset: String, CaseIterable, Identifiable {
    case standard = "Standard"
    case richContrast = "Rich Contrast"
    case vibrant = "Vibrant"
    case warm = "Warm"
    case cool = "Cool"

    var id: String { rawValue }
}

enum PortraitLightingMode: String, CaseIterable, Identifiable {
    case natural = "NATURAL LIGHT"
    case studio = "STUDIO LIGHT"
    case contour = "CONTOUR LIGHT"
    case stage = "STAGE LIGHT"

    var id: String { rawValue }
}

enum AspectSetting: String, CaseIterable {
    case fourThree = "4:3"
    case sixteenNine = "16:9"
    case square = "1:1"

    var ratio: CGFloat {
        switch self {
        case .fourThree: return 3.0 / 4.0
        case .sixteenNine: return 9.0 / 16.0
        case .square: return 1.0
        }
    }

    var next: AspectSetting {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

enum ResolutionPreset: String, CaseIterable {
    case heif24 = "HEIF\n24"
    case heif12 = "HEIF\n12"
    case jpeg12 = "JPEG\n12"
    case raw12 = "RAW\n12"

    var topLabel: String {
        rawValue.components(separatedBy: "\n").first ?? "HEIF"
    }

    var bottomLabel: String {
        rawValue.components(separatedBy: "\n").last ?? "24"
    }

    var next: ResolutionPreset {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

enum VideoQualityPreset: String, CaseIterable {
    case hd30 = "HD · 30"
    case uhd30 = "4K · 30"
    case uhd60 = "4K · 60"

    var targetWidth: Int32 {
        switch self {
        case .hd30: return 1920
        case .uhd30, .uhd60: return 3840
        }
    }

    var targetHeight: Int32 {
        switch self {
        case .hd30: return 1080
        case .uhd30, .uhd60: return 2160
        }
    }

    var targetFPS: Double {
        switch self {
        case .hd30, .uhd30: return 30.0
        case .uhd60: return 60.0
        }
    }
}

private enum SessionPipelineMode: Equatable {
    case photo
    case video
    case sloMo
}

private struct CaptureRequestContext {
    let aspect: AspectSetting
    let filter: CameraFilter
    let style: PhotoStylePreset
    let resolution: ResolutionPreset
    let isLivePhoto: Bool
    let isRaw: Bool
    let applyPortraitDepth: Bool
    let aperture: Double
    let lighting: PortraitLightingMode
    var photoData: Data?
    var liveMovieURL: URL?
    var photoFinished = false
    var movieFinished = false
}

// MARK: - CameraService

final class CameraService: NSObject, ObservableObject {
    let session = AVCaptureSession()

    @Published private(set) var position: AVCaptureDevice.Position = .back
    @Published private(set) var isFrontAuthorized = false
    @Published private(set) var isRecording = false
    @Published private(set) var recordingSeconds = 0
    @Published private(set) var lastThumbnail: UIImage?
    @Published private(set) var flashPulse = false

    // Real-time neural Portrait preview (front camera when Depth / Portrait / Cinematic active)
    @Published private(set) var portraitPreviewImage: UIImage?

    // Real Panorama stitching progress & preview strip
    @Published private(set) var isPanoCapturing = false
    @Published private(set) var panoProgress: CGFloat = 0.0
    @Published private(set) var panoPreviewStrip: UIImage?

    // Actual locked hardware video format badge (e.g. "4K · 60", "4K · 30", "HD · 60", "HD · 120")
    @Published private(set) var activeVideoBadge: String = "HD · 30"
    @Published private(set) var activeSloMoBadge: String = "HD · 120"
    @Published private(set) var isRawSupported = false
    @Published private(set) var isLivePhotoSupported = false

    weak var volumeSlider: UISlider?
    var onVolumeShutter: (() -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.brokencam.session")
    private let videoDataQueue = DispatchQueue(label: "com.brokencam.videodata", qos: .userInitiated)
    private let ciContext = CIContext()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var isConfiguredForFront = false
    private var currentPipelineMode: SessionPipelineMode = .photo
    private var isCapturingPhoto = false
    private var isTogglingCamera = false
    private var recordingTimer: Timer?
    private var activeTempVideoURL: URL?

    // Pending photo/live-photo requests keyed by AVCaptureResolvedPhotoSettings.uniqueID
    private var pendingCaptures: [Int64: CaptureRequestContext] = [:]
    private var activeCaptureConfig: CaptureRequestContext?

    // Live Portrait / Video frame processing flags (accessed on videoDataQueue)
    private var livePortraitEnabled = false
    private var liveApertureValue: Double = 2.8
    private var liveLightingMode: PortraitLightingMode = .natural
    private var liveFilterPreset: CameraFilter = .original
    private var liveStylePreset: PhotoStylePreset = .standard
    private var lastPortraitFrameAt: CFTimeInterval = 0
    private var personSegmentationRequest: VNGeneratePersonSegmentationRequest = {
        let req = VNGeneratePersonSegmentationRequest()
        req.qualityLevel = .balanced
        req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return req
    }()

    // Real Panorama frame stitching state (accessed on videoDataQueue)
    private var panoActiveInternal = false
    private var panoMoveRight = true
    private var panoReferenceImage: CIImage?
    private var panoLastSampleAt: CFTimeInterval = 0
    private var panoStrips: [CGImage] = []
    private var panoAccumulatedShift: CGFloat = 0
    private let panoTargetTotalShift: CGFloat = 1400
    private var panoFilter: CameraFilter = .original
    private var panoStyle: PhotoStylePreset = .standard

    // Volume shutter state (active in foreground, hides system HUD)
    private var volumeObservation: NSKeyValueObservation?
    private var savedVolume: Float = 0.5
    private var didAdjustVolume = false
    private var ignoreVolumeTarget: Float?
    private var ignoreVolumeUntil: Date = .distantPast
    private var lastVolumeShutterAt: Date = .distantPast

    // Persisted desired hardware config
    private var desiredExposureBias: Float = 0.0
    private var desiredVideoQuality: VideoQualityPreset = .hd30

    var isBackCamera: Bool { position == .back }

    override init() {
        super.init()
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        isFrontAuthorized = (status == .authorized)
        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoDataOutput.setSampleBufferDelegate(self, queue: videoDataQueue)
        loadLatestLibraryThumbnailIfAuthorized()
    }

    // MARK: - Permissions

    func requestCameraPermissionOnLaunch() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .notDetermined {
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    self?.isFrontAuthorized = granted
                    self?.requestPhotoLibraryThumbnailAccessIfNeeded()
                }
            }
        } else {
            DispatchQueue.main.async {
                self.isFrontAuthorized = (status == .authorized)
                self.requestPhotoLibraryThumbnailAccessIfNeeded()
            }
        }
    }

    private func requestPhotoLibraryThumbnailAccessIfNeeded() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] newStatus in
                if newStatus == .authorized || newStatus == .limited {
                    self?.loadLatestLibraryThumbnailIfAuthorized()
                }
            }
        } else if status == .authorized || status == .limited {
            loadLatestLibraryThumbnailIfAuthorized()
        }
    }

    // MARK: - Live Portrait & Mode Sync

    func updateLivePortraitSettings(
        enabled: Bool,
        aperture: Double,
        lighting: PortraitLightingMode,
        filter: CameraFilter,
        style: PhotoStylePreset
    ) {
        videoDataQueue.async { [weak self] in
            guard let self else { return }
            self.livePortraitEnabled = enabled
            self.liveApertureValue = aperture
            self.liveLightingMode = lighting
            self.liveFilterPreset = filter
            self.liveStylePreset = style
            if !enabled {
                DispatchQueue.main.async {
                    self.portraitPreviewImage = nil
                }
            }
        }
    }

    func setPipelineMode(isVideoStyle: Bool, isSloMo: Bool) {
        let target: SessionPipelineMode = isSloMo ? .sloMo : (isVideoStyle ? .video : .photo)
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let changed = (self.currentPipelineMode != target)
            self.currentPipelineMode = target
            guard self.isConfiguredForFront, changed else { return }
            self.applyPipelineOutputsAndFormat()
        }
    }

    // MARK: - Camera Switching (Rear Stays Pure Black & Dead)

    @discardableResult
    func switchToPosition(_ target: AVCaptureDevice.Position) -> Bool {
        guard position != target else { return false }
        return toggleCamera()
    }

    @discardableResult
    func toggleCamera() -> Bool {
        guard !isTogglingCamera else { return false }
        isTogglingCamera = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.isTogglingCamera = false
        }

        if isRecording {
            stopRecording()
        }
        if isPanoCapturing {
            cancelPanoCapture()
        }

        let nextPosition: AVCaptureDevice.Position = (position == .back) ? .front : .back
        position = nextPosition

        if nextPosition == .front {
            startFrontCameraIfPermitted()
        } else {
            portraitPreviewImage = nil
            stopSession()
        }
        return true
    }

    func setExposureBias(_ bias: Float) {
        desiredExposureBias = bias
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoInput?.device else { return }
            let clamped = min(max(bias, device.minExposureTargetBias), device.maxExposureTargetBias)
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                return
            }
        }
    }

    func applyVideoQuality(_ quality: VideoQualityPreset) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.desiredVideoQuality = quality
            guard self.isConfiguredForFront, self.currentPipelineMode == .video else { return }
            self.lockBestVideoFormat(for: quality)
        }
    }

    func handleDidEnterBackground() {
        if isRecording {
            stopRecording()
        }
        if isPanoCapturing {
            cancelPanoCapture()
        }
        stopVolumeShutterObserver()
        stopSession()
    }

    func handleDidBecomeActive() {
        loadLatestLibraryThumbnailIfAuthorized()
        startVolumeShutterObserver()
        if position == .front {
            startFrontCameraIfPermitted()
        }
    }

    // MARK: - Volume Button Shutter

    func startVolumeShutterObserver() {
        guard volumeObservation == nil else { return }
        let audioSession = AVAudioSession.sharedInstance()
        do {
            if audioInput != nil {
                try audioSession.setCategory(.playAndRecord, options: [.mixWithOthers, .defaultToSpeaker])
            } else {
                try audioSession.setCategory(.playback, options: [.mixWithOthers])
            }
            try audioSession.setActive(true)
        } catch {
            // Best effort only.
        }

        savedVolume = audioSession.outputVolume
        if volumeSlider != nil && (savedVolume <= 0.08 || savedVolume >= 0.92) {
            didAdjustVolume = true
            recenterVolume(to: 0.5)
        }

        volumeObservation = audioSession.observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
            let oldVol = change.oldValue
            let newVol = change.newValue
            DispatchQueue.main.async {
                self?.handleVolumeEvent(oldVol: oldVol, newVol: newVol)
            }
        }
    }

    private func stopVolumeShutterObserver() {
        volumeObservation?.invalidate()
        volumeObservation = nil
        ignoreVolumeTarget = nil

        if didAdjustVolume {
            volumeSlider?.setValue(min(max(savedVolume, 0.0), 1.0), animated: false)
            volumeSlider?.sendActions(for: .valueChanged)
            didAdjustVolume = false
        }
    }

    private func recenterVolume(to target: Float) {
        ignoreVolumeTarget = target
        ignoreVolumeUntil = Date().addingTimeInterval(0.7)
        volumeSlider?.setValue(target, animated: false)
        volumeSlider?.sendActions(for: .valueChanged)
    }

    private func handleVolumeEvent(oldVol: Float?, newVol: Float?) {
        guard let newVol else { return }
        let now = Date()

        if let target = ignoreVolumeTarget, now < ignoreVolumeUntil, abs(newVol - target) < 0.01 {
            ignoreVolumeTarget = nil
            return
        }
        if now >= ignoreVolumeUntil {
            ignoreVolumeTarget = nil
        }

        if let oldVol, abs(newVol - oldVol) < 0.005 {
            return
        }

        guard now.timeIntervalSince(lastVolumeShutterAt) > 0.25 else { return }
        lastVolumeShutterAt = now

        onVolumeShutter?()

        if volumeSlider != nil && (newVol <= 0.08 || newVol >= 0.92) {
            didAdjustVolume = true
            recenterVolume(to: 0.5)
        }
    }

    // MARK: - Capture Session Configuration

    func startFrontCameraIfPermitted() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            isFrontAuthorized = true
            sessionQueue.async { [weak self] in
                guard let self else { return }
                self.configureFrontSessionIfNeeded()
                guard self.position == .front, !self.session.isRunning else { return }
                self.session.startRunning()
                self.applyExposureBiasIfReady()
            }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isFrontAuthorized = granted
                    if granted && self.position == .front {
                        self.startFrontCameraIfPermitted()
                    }
                }
            }
        default:
            isFrontAuthorized = false
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configureFrontSessionIfNeeded() {
        if isConfiguredForFront {
            applyPipelineOutputsAndFormat()
            return
        }

        session.beginConfiguration()

        if let existing = videoInput {
            session.removeInput(existing)
            videoInput = nil
        }

        guard let frontDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: frontDevice),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }

        session.addInput(input)
        videoInput = input

        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }

        isConfiguredForFront = true
        session.commitConfiguration()

        applyPipelineOutputsAndFormat()
    }

    /// Dynamically swaps outputs so Live Photos + VideoDataOutput (Portrait/Pano) run in Photo modes
    /// and MovieFileOutput + native 4K60/Slo-Mo formats run in Video modes.
    private func applyPipelineOutputsAndFormat() {
        session.beginConfiguration()

        switch currentPipelineMode {
        case .photo:
            if session.outputs.contains(movieOutput) {
                session.removeOutput(movieOutput)
            }
            if !session.outputs.contains(videoDataOutput), session.canAddOutput(videoDataOutput) {
                session.addOutput(videoDataOutput)
            }
            if session.canSetSessionPreset(.photo) {
                session.sessionPreset = .photo
            } else if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }
            if photoOutput.isLivePhotoCaptureSupported {
                photoOutput.isLivePhotoCaptureEnabled = true
            }
            updatePhotoMaxDimensions(targetMegapixels: 24)
            configureMirroring(on: photoOutput.connection(with: .video))
            configureMirroring(on: videoDataOutput.connection(with: .video))

        case .video:
            if photoOutput.isLivePhotoCaptureEnabled {
                photoOutput.isLivePhotoCaptureEnabled = false
            }
            if session.outputs.contains(videoDataOutput) {
                session.removeOutput(videoDataOutput)
            }
            if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) {
                session.addOutput(movieOutput)
            }
            if session.canSetSessionPreset(.inputPriority) {
                session.sessionPreset = .inputPriority
            }
            attachAudioInputIfAuthorized(alreadyInConfig: true)
            session.commitConfiguration()
            lockBestVideoFormat(for: desiredVideoQuality)
            publishCapabilities()
            DispatchQueue.main.async {
                self.portraitPreviewImage = nil
            }
            return

        case .sloMo:
            if photoOutput.isLivePhotoCaptureEnabled {
                photoOutput.isLivePhotoCaptureEnabled = false
            }
            if session.outputs.contains(videoDataOutput) {
                session.removeOutput(videoDataOutput)
            }
            if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) {
                session.addOutput(movieOutput)
            }
            if session.canSetSessionPreset(.inputPriority) {
                session.sessionPreset = .inputPriority
            }
            attachAudioInputIfAuthorized(alreadyInConfig: true)
            session.commitConfiguration()
            lockBestSloMoFormat()
            publishCapabilities()
            DispatchQueue.main.async {
                self.portraitPreviewImage = nil
            }
            return
        }

        session.commitConfiguration()
        publishCapabilities()
    }

    private func publishCapabilities() {
        let liveSupported = photoOutput.isLivePhotoCaptureSupported && photoOutput.isLivePhotoCaptureEnabled
        let rawSupported = !photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
        DispatchQueue.main.async {
            self.isLivePhotoSupported = liveSupported
            self.isRawSupported = rawSupported
        }
    }

    private func updatePhotoMaxDimensions(targetMegapixels: Int) {
        guard let device = videoInput?.device else { return }
        let supported = device.activeFormat.supportedMaxPhotoDimensions
        guard !supported.isEmpty else { return }

        let targetPixels = Int64(targetMegapixels) * 1_000_000
        let sorted = supported.sorted { Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height) }

        let chosen: CMVideoDimensions
        if targetMegapixels >= 24 {
            chosen = sorted.last!
        } else {
            chosen = sorted.last(where: { Int64($0.width) * Int64($0.height) <= targetPixels + 1_500_000 }) ?? sorted.last!
        }
        photoOutput.maxPhotoDimensions = chosen
    }

    private func lockBestVideoFormat(for quality: VideoQualityPreset) {
        guard let device = videoInput?.device else { return }
        let formats = device.formats

        func formatSupports(_ f: AVCaptureDevice.Format, w: Int32, h: Int32, fps: Double) -> Bool {
            let dims = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard dims.width == w && dims.height == h else { return false }
            return f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= fps - 0.5 }
        }

        let targetW = quality.targetWidth
        let targetH = quality.targetHeight
        let targetFPS = quality.targetFPS

        let candidates: [(Int32, Int32, Double)] = [
            (targetW, targetH, targetFPS),
            (targetW, targetH, 30.0),
            (1920, 1080, targetFPS),
            (1920, 1080, 30.0)
        ]

        var chosenFormat: AVCaptureDevice.Format?
        var chosenFPS: Double = 30.0
        var chosenBadge = "HD · 30"

        for (w, h, fps) in candidates {
            if let match = formats.first(where: { formatSupports($0, w: w, h: h, fps: fps) }) {
                chosenFormat = match
                chosenFPS = fps
                chosenBadge = (w >= 3840 ? "4K" : "HD") + " · " + String(Int(fps))
                break
            }
        }

        guard let format = chosenFormat else {
            if session.canSetSessionPreset(.high) {
                session.beginConfiguration()
                session.sessionPreset = .high
                session.commitConfiguration()
            }
            configureMirroring(on: movieOutput.connection(with: .video))
            DispatchQueue.main.async { self.activeVideoBadge = "HD · 30" }
            return
        }

        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(chosenFPS))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            // Fall back to existing format cleanly.
        }

        configureMirroring(on: movieOutput.connection(with: .video))
        DispatchQueue.main.async {
            self.activeVideoBadge = chosenBadge
        }
    }

    private func lockBestSloMoFormat() {
        guard let device = videoInput?.device else { return }
        let targetFPSCandidates: [Double] = [240.0, 120.0, 60.0]
        var bestFormat: AVCaptureDevice.Format?
        var bestFPS: Double = 30.0

        for fps in targetFPSCandidates {
            if let match = device.formats.first(where: { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                return dims.height >= 720 && format.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= fps - 0.5 }
            }) {
                bestFormat = match
                bestFPS = fps
                break
            }
        }

        guard let format = bestFormat else {
            configureMirroring(on: movieOutput.connection(with: .video))
            return
        }

        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(bestFPS))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            return
        }

        configureMirroring(on: movieOutput.connection(with: .video))
        DispatchQueue.main.async {
            self.activeSloMoBadge = "HD · \(Int(bestFPS))"
        }
    }

    private func attachAudioInputIfAuthorized(alreadyInConfig: Bool = false) {
        guard audioInput == nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = AVCaptureDevice.default(for: .audio),
              let micInput = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(micInput) else { return }

        if !alreadyInConfig {
            session.beginConfiguration()
        }
        session.addInput(micInput)
        audioInput = micInput
        if !alreadyInConfig {
            session.commitConfiguration()
        }
    }

    private func configureMirroring(on connection: AVCaptureConnection?) {
        guard let connection else { return }
        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        if connection.isVideoMirroringSupported {
            connection.isVideoMirrored = true
        }
    }

    private func applyExposureBiasIfReady() {
        guard let device = videoInput?.device else { return }
        let clamped = min(max(desiredExposureBias, device.minExposureTargetBias), device.maxExposureTargetBias)
        do {
            try device.lockForConfiguration()
            device.setExposureTargetBias(clamped, completionHandler: nil)
            device.unlockForConfiguration()
        } catch {
            return
        }
    }

    // MARK: - Capture Photo (Live Photo / HEIF 24 & 12 / JPEG / RAW DNG / Portrait Depth)

    func captureSelfiePhoto(
        flash: FlashSetting,
        aspect: AspectSetting,
        filter: CameraFilter,
        style: PhotoStylePreset,
        resolution: ResolutionPreset,
        liveEnabled: Bool,
        applyPortraitDepth: Bool,
        aperture: Double,
        lighting: PortraitLightingMode
    ) {
        guard position == .front, isFrontAuthorized, !isCapturingPhoto else { return }
        isCapturingPhoto = true

        triggerShutterFlash()

        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else {
                DispatchQueue.main.async {
                    self?.isCapturingPhoto = false
                }
                return
            }

            // Ensure we're in photo pipeline (with live/videoData output)
            if self.currentPipelineMode != .photo {
                self.currentPipelineMode = .photo
                self.applyPipelineOutputsAndFormat()
            }

            // Update max photo dimensions for HEIF 24 vs 12
            let targetMP = (resolution == .heif24) ? 24 : 12
            self.updatePhotoMaxDimensions(targetMegapixels: targetMP)

            let availableRaw = self.photoOutput.availableRawPhotoPixelFormatTypes.first
            let wantRaw = (resolution == .raw12) && (availableRaw != nil)

            let settings: AVCapturePhotoSettings
            if wantRaw, let rawType = availableRaw {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
            } else if (resolution == .heif24 || resolution == .heif12),
                      self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            } else if self.photoOutput.availablePhotoCodecTypes.contains(.jpeg) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            } else {
                settings = AVCapturePhotoSettings()
            }

            let supportedMax = self.photoOutput.maxPhotoDimensions
            if supportedMax.width > 0 && supportedMax.height > 0 {
                settings.maxPhotoDimensions = supportedMax
            }

            if self.photoOutput.supportedFlashModes.contains(flash.avFlashMode) {
                settings.flashMode = flash.avFlashMode
            }

            // Live Photo cannot be combined with RAW or suspended state
            let canShootLive = liveEnabled
                && !wantRaw
                && !applyPortraitDepth
                && self.photoOutput.isLivePhotoCaptureEnabled
                && !self.photoOutput.isLivePhotoCaptureSuspended

            var liveURL: URL?
            if canShootLive {
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("live-\(UUID().uuidString).mov")
                settings.livePhotoMovieFileURL = url
                liveURL = url
            }

            self.activeCaptureConfig = CaptureRequestContext(
                aspect: aspect,
                filter: filter,
                style: style,
                resolution: resolution,
                isLivePhoto: canShootLive,
                isRaw: wantRaw,
                applyPortraitDepth: applyPortraitDepth,
                aperture: aperture,
                lighting: lighting,
                photoData: nil,
                liveMovieURL: liveURL
            )

            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func triggerShutterFlash() {
        DispatchQueue.main.async {
            self.flashPulse = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                self.flashPulse = false
            }
        }
    }

    // MARK: - Record Video (Real 4K/HD/Slo-Mo Front Video)

    func toggleSelfieRecording() {
        guard position == .front, isFrontAuthorized else { return }
        if isRecording {
            stopRecording()
        } else {
            let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            if micStatus == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                    self?.beginMovieRecording()
                }
            } else {
                beginMovieRecording()
            }
        }
    }

    private func beginMovieRecording() {
        sessionQueue.async { [weak self] in
            guard let self,
                  self.position == .front,
                  self.session.isRunning else { return }

            if self.currentPipelineMode == .photo {
                self.currentPipelineMode = .video
                self.applyPipelineOutputsAndFormat()
            }

            guard !self.movieOutput.isRecording else { return }

            self.attachAudioInputIfAuthorized()
            self.configureMirroring(on: self.movieOutput.connection(with: .video))

            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("selfie-\(UUID().uuidString).mov")
            self.activeTempVideoURL = url
            self.movieOutput.startRecording(to: url, recordingDelegate: self)

            DispatchQueue.main.async {
                self.isRecording = true
                self.recordingSeconds = 0
                self.recordingTimer?.invalidate()
                self.recordingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.recordingSeconds += 1
                }
            }
        }
    }

    func stopRecording() {
        recordingTimer?.invalidate()
        recordingTimer = nil

        sessionQueue.async { [weak self] in
            guard let self, self.movieOutput.isRecording else { return }
            self.movieOutput.stopRecording()
        }

        DispatchQueue.main.async {
            self.isRecording = false
        }
    }

    // MARK: - Real Panorama Capture & Stitching (Front Camera)

    func togglePanoCapture(moveRight: Bool, filter: CameraFilter, style: PhotoStylePreset) {
        guard position == .front, isFrontAuthorized else { return }
        if isPanoCapturing {
            finishPanoCapture()
        } else {
            startPanoCapture(moveRight: moveRight, filter: filter, style: style)
        }
    }

    private func startPanoCapture(moveRight: Bool, filter: CameraFilter, style: PhotoStylePreset) {
        videoDataQueue.async { [weak self] in
            guard let self else { return }
            self.panoStrips.removeAll()
            self.panoReferenceImage = nil
            self.panoAccumulatedShift = 0
            self.panoLastSampleAt = 0
            self.panoMoveRight = moveRight
            self.panoFilter = filter
            self.panoStyle = style
            self.panoActiveInternal = true
            DispatchQueue.main.async {
                self.isPanoCapturing = true
                self.panoProgress = 0
                self.panoPreviewStrip = nil
            }
        }
    }

    func cancelPanoCapture() {
        videoDataQueue.async { [weak self] in
            guard let self else { return }
            self.panoActiveInternal = false
            self.panoStrips.removeAll()
            self.panoReferenceImage = nil
            self.panoAccumulatedShift = 0
            DispatchQueue.main.async {
                self.isPanoCapturing = false
                self.panoProgress = 0
                self.panoPreviewStrip = nil
            }
        }
    }

    private func finishPanoCapture() {
        videoDataQueue.async { [weak self] in
            guard let self else { return }
            self.panoActiveInternal = false
            let strips = self.panoStrips
            let filter = self.panoFilter
            let style = self.panoStyle
            let moveRight = self.panoMoveRight
            self.panoStrips.removeAll()
            self.panoReferenceImage = nil
            self.panoAccumulatedShift = 0

            DispatchQueue.main.async {
                self.isPanoCapturing = false
                self.panoProgress = 0
                self.panoPreviewStrip = nil
            }

            guard let stitched = self.stitchPanorama(strips: strips, moveRight: moveRight, filter: filter, style: style) else {
                return
            }

            DispatchQueue.main.async {
                self.lastThumbnail = stitched
            }

            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                guard status == .authorized || status == .limited else { return }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAsset(from: stitched)
                }, completionHandler: nil)
            }
        }
    }

    private func processPanoFrame(_ ciImage: CIImage) {
        let now = CACurrentMediaTime()
        guard now - panoLastSampleAt >= 0.08 else { return }
        panoLastSampleAt = now

        // Downscale frame for fast, smooth Panorama stitching
        let targetHeight: CGFloat = 640
        let scale = targetHeight / max(ciImage.extent.height, 1)
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = scaled.extent

        guard let prev = panoReferenceImage else {
            panoReferenceImage = scaled
            // Grab initial center-edge strip
            let initialWidth = min(extent.width * 0.4, 200)
            let cropRect = CGRect(
                x: panoMoveRight ? extent.minX : extent.maxX - initialWidth,
                y: extent.minY,
                width: initialWidth,
                height: extent.height
            )
            if let cg = ciContext.createCGImage(scaled, from: cropRect) {
                panoStrips.append(cg)
                updateLivePanoPreviewStrip()
            }
            return
        }

        // Measure real horizontal pan displacement with Vision
        let request = VNTranslationalImageRegistrationRequest(targetedCIImage: prev, options: [:])
        let handler = VNImageRequestHandler(ciImage: scaled, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return
        }

        guard let obs = request.results?.first as? VNImageTranslationAlignmentObservation else { return }
        let dx = abs(obs.alignmentTransform.tx)
        guard dx >= 20 else { return }

        let sliceWidth = min(max(dx, 24), extent.width * 0.45)
        let sliceX = panoMoveRight ? (extent.maxX - sliceWidth) : extent.minX
        let cropRect = CGRect(x: sliceX, y: extent.minY, width: sliceWidth, height: extent.height)

        if let cg = ciContext.createCGImage(scaled, from: cropRect) {
            panoStrips.append(cg)
            panoReferenceImage = scaled
            panoAccumulatedShift += sliceWidth

            let progress = min(1.0, panoAccumulatedShift / panoTargetTotalShift)
            DispatchQueue.main.async {
                self.panoProgress = progress
            }
            updateLivePanoPreviewStrip()

            if panoAccumulatedShift >= panoTargetTotalShift {
                finishPanoCapture()
            }
        }
    }

    private func updateLivePanoPreviewStrip() {
        let preview = stitchPanorama(strips: panoStrips, moveRight: panoMoveRight, filter: panoFilter, style: panoStyle, maxHeight: 120)
        DispatchQueue.main.async {
            self.panoPreviewStrip = preview
        }
    }

    private func stitchPanorama(
        strips: [CGImage],
        moveRight: Bool,
        filter: CameraFilter,
        style: PhotoStylePreset,
        maxHeight: CGFloat? = nil
    ) -> UIImage? {
        guard !strips.isEmpty else { return nil }
        let ordered = moveRight ? strips : strips.reversed()
        let totalWidth = ordered.reduce(0) { $0 + $1.width }
        let height = ordered[0].height
        guard totalWidth > 0 && height > 0 else { return nil }

        let scale: CGFloat
        if let maxHeight {
            scale = min(1.0, maxHeight / CGFloat(height))
        } else {
            scale = 1.0
        }

        let outW = max(1, Int(CGFloat(totalWidth) * scale))
        let outH = max(1, Int(CGFloat(height) * scale))

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outW, height: outH))
        let rawUIImage = renderer.image { _ in
            var x: CGFloat = 0
            for strip in ordered {
                let w = CGFloat(strip.width) * scale
                let rect = CGRect(x: x, y: 0, width: w + 1, height: CGFloat(outH))
                UIImage(cgImage: strip).draw(in: rect)
                x += w
            }
        }

        if maxHeight != nil || (filter == .original && style == .standard) {
            return rawUIImage
        }

        guard let ci = CIImage(image: rawUIImage) else { return rawUIImage }
        let styled = applyStyleAndFilter(to: ci, style: style, filter: filter)
        guard let cg = ciContext.createCGImage(styled, from: styled.extent) else { return rawUIImage }
        return UIImage(cgImage: cg)
    }

    // MARK: - CoreImage Portrait Blur, Styles, Filters, Crop & Encoding

    private func applyStyleAndFilter(
        to image: CIImage,
        style: PhotoStylePreset,
        filter: CameraFilter
    ) -> CIImage {
        var ciImage = image

        switch style {
        case .standard:
            break
        case .richContrast:
            ciImage = ciImage.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1.22,
                kCIInputBrightnessKey: -0.02
            ])
        case .vibrant:
            ciImage = ciImage.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.28
            ])
        case .warm:
            ciImage = ciImage.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 5200, y: 0)
            ])
        case .cool:
            ciImage = ciImage.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 7900, y: 0)
            ])
        }

        switch filter {
        case .original:
            break
        case .vivid:
            ciImage = ciImage.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.38,
                kCIInputContrastKey: 1.1
            ])
        case .dramatic:
            ciImage = ciImage.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.72,
                kCIInputContrastKey: 1.28
            ])
        case .mono:
            ciImage = ciImage.applyingFilter("CIPhotoEffectMono")
        case .silvertone:
            ciImage = ciImage.applyingFilter("CIPhotoEffectTonal")
        case .noir:
            ciImage = ciImage.applyingFilter("CIPhotoEffectNoir")
        }

        return ciImage
    }

    private func applyPortraitDepthBlur(
        to image: CIImage,
        aperture: Double,
        lighting: PortraitLightingMode,
        accurate: Bool
    ) -> CIImage {
        let req = accurate ? VNGeneratePersonSegmentationRequest() : personSegmentationRequest
        if accurate {
            req.qualityLevel = .accurate
            req.outputPixelFormat = kCVPixelFormatType_OneComponent8
        }

        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        do {
            try handler.perform([req])
        } catch {
            return image
        }

        guard let maskBuffer = req.results?.first?.pixelBuffer else { return image }
        let rawMask = CIImage(cvPixelBuffer: maskBuffer)
        let scaleX = image.extent.width / max(rawMask.extent.width, 1)
        let scaleY = image.extent.height / max(rawMask.extent.height, 1)
        let mask = rawMask.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        // Map f 1.4 -> strong bokeh, f 16.0 -> sharp
        let sigma = max(0.0, ((16.0 - aperture) / 14.6) * (accurate ? 34.0 : 20.0))

        var background: CIImage
        if lighting == .stage {
            background = CIImage(color: .black).cropped(to: image.extent)
        } else if sigma > 0.5 {
            background = image
                .clampedToExtent()
                .applyingGaussianBlur(sigma: sigma)
                .cropped(to: image.extent)
        } else {
            background = image
        }

        var foreground = image
        switch lighting {
        case .natural:
            break
        case .studio:
            foreground = image.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: 0.06,
                kCIInputContrastKey: 1.05
            ])
        case .contour:
            foreground = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1.22,
                kCIInputSaturationKey: 1.05
            ])
        case .stage:
            foreground = image.applyingFilter("CIColorControls", parameters: [
                kCIInputContrastKey: 1.15
            ])
        }

        return foreground.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: mask
        ])
    }

    private func processAndEncodePhoto(_ rawData: Data, context: CaptureRequestContext) -> (data: Data, uti: String) {
        if context.isRaw {
            return (rawData, UTType.rawImage.identifier)
        }

        let wantHEIF = (context.resolution == .heif24 || context.resolution == .heif12)
        let needsCrop = (context.aspect != .fourThree)
        let needsFilter = (context.filter != .original)
        let needsStyle = (context.style != .standard)
        let needsPortrait = context.applyPortraitDepth

        // Fast path: preserve native HEIF/JPEG bytes & metadata when no edits needed
        if !needsCrop && !needsFilter && !needsStyle && !needsPortrait {
            let uti = wantHEIF ? UTType.heic.identifier : UTType.jpeg.identifier
            return (rawData, uti)
        }

        guard var ciImage = CIImage(data: rawData, options: [.applyOrientationProperty: true]) else {
            return (rawData, UTType.jpeg.identifier)
        }

        if needsPortrait {
            ciImage = applyPortraitDepthBlur(
                to: ciImage,
                aperture: context.aperture,
                lighting: context.lighting,
                accurate: true
            )
        }

        ciImage = applyStyleAndFilter(to: ciImage, style: context.style, filter: context.filter)

        if needsCrop {
            let extent = ciImage.extent
            let targetRatio = context.aspect.ratio
            let currentRatio = extent.width / max(extent.height, 1)
            let cropRect: CGRect
            if currentRatio > targetRatio {
                let newWidth = extent.height * targetRatio
                cropRect = CGRect(
                    x: extent.origin.x + (extent.width - newWidth) / 2.0,
                    y: extent.origin.y,
                    width: newWidth,
                    height: extent.height
                )
            } else {
                let newHeight = extent.width / targetRatio
                cropRect = CGRect(
                    x: extent.origin.x,
                    y: extent.origin.y + (extent.height - newHeight) / 2.0,
                    width: extent.width,
                    height: newHeight
                )
            }
            ciImage = ciImage.cropped(to: cropRect)
        }

        if wantHEIF, let heif = ciContext.heifRepresentation(of: ciImage, format: .RGBA8, colorSpace: colorSpace, options: [:]) {
            return (heif, UTType.heic.identifier)
        }

        if let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent),
           let jpeg = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.92) {
            return (jpeg, UTType.jpeg.identifier)
        }

        return (rawData, UTType.jpeg.identifier)
    }

    private func finalizeCaptureIfReady(uniqueID: Int64) {
        guard let ctx = pendingCaptures[uniqueID] else { return }

        if ctx.isLivePhoto {
            guard ctx.photoFinished && ctx.movieFinished else { return }
        } else {
            guard ctx.photoFinished else { return }
        }

        pendingCaptures.removeValue(forKey: uniqueID)

        guard let rawPhotoData = ctx.photoData else {
            if let url = ctx.liveMovieURL {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }

        let processed = processAndEncodePhoto(rawPhotoData, context: ctx)
        if let thumb = UIImage(data: processed.data) {
            DispatchQueue.main.async {
                self.lastThumbnail = thumb
            }
        }

        let movieURL = ctx.isLivePhoto ? ctx.liveMovieURL : nil

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                if let movieURL { try? FileManager.default.removeItem(at: movieURL) }
                return
            }

            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let photoOptions = PHAssetResourceCreationOptions()
                photoOptions.uniformTypeIdentifier = processed.uti
                request.addResource(with: .photo, data: processed.data, options: photoOptions)

                if let movieURL, FileManager.default.fileExists(atPath: movieURL.path) {
                    let videoOptions = PHAssetResourceCreationOptions()
                    videoOptions.shouldMoveFile = true
                    request.addResource(with: .pairedVideo, fileURL: movieURL, options: videoOptions)
                }
            }) { _, _ in
                if let movieURL, FileManager.default.fileExists(atPath: movieURL.path) {
                    try? FileManager.default.removeItem(at: movieURL)
                }
            }
        }
    }

    // MARK: - Video Save & Thumbnail Helpers

    private func saveVideoFile(at url: URL) {
        generateVideoThumbnail(for: url)

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                try? FileManager.default.removeItem(at: url)
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { _, _ in
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func generateVideoThumbnail(for url: URL) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
                let image = UIImage(cgImage: cgImage)
                DispatchQueue.main.async {
                    self?.lastThumbnail = image
                }
            }
        }
    }

    func loadLatestLibraryThumbnailIfAuthorized() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1

        guard let asset = PHAsset.fetchAssets(with: options).firstObject else { return }
        let manager = PHImageManager.default()
        let requestOptions = PHImageRequestOptions()
        requestOptions.deliveryMode = .opportunistic
        requestOptions.isSynchronous = false
        manager.requestImage(
            for: asset,
            targetSize: CGSize(width: 240, height: 240),
            contentMode: .aspectFill,
            options: requestOptions
        ) { [weak self] image, _ in
            guard let image else { return }
            DispatchQueue.main.async {
                self?.lastThumbnail = image
            }
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (Live Portrait Blur + Pano Stitching)

extension CameraService: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard position == .front,
              (panoActiveInternal || livePortraitEnabled),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)

        if panoActiveInternal {
            processPanoFrame(ciImage)
            return
        }

        // Throttle real-time neural Portrait segmentation to ~15fps to keep device cool
        let now = CACurrentMediaTime()
        guard now - lastPortraitFrameAt >= 0.065 else { return }
        lastPortraitFrameAt = now

        var result = applyPortraitDepthBlur(
            to: ciImage,
            aperture: liveApertureValue,
            lighting: liveLightingMode,
            accurate: false
        )
        result = applyStyleAndFilter(to: result, style: liveStylePreset, filter: liveFilterPreset)

        guard let cgImage = ciContext.createCGImage(result, from: result.extent) else { return }
        let frame = UIImage(cgImage: cgImage)
        DispatchQueue.main.async {
            guard self.livePortraitEnabled, self.position == .front else { return }
            self.portraitPreviewImage = frame
        }
    }
}

// MARK: - AVCapturePhotoCaptureDelegate (Stills + Live Photos + RAW DNG)

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings
    ) {
        sessionQueue.async { [weak self] in
            guard let self, let config = self.activeCaptureConfig else { return }
            self.pendingCaptures[resolvedSettings.uniqueID] = config
            self.activeCaptureConfig = nil
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let id = photo.resolvedSettings.uniqueID
        let data = (error == nil) ? photo.fileDataRepresentation() : nil

        DispatchQueue.main.async {
            self.isCapturingPhoto = false
        }

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if var ctx = self.pendingCaptures[id] {
                ctx.photoData = data
                ctx.photoFinished = true
                self.pendingCaptures[id] = ctx
                self.finalizeCaptureIfReady(uniqueID: id)
            } else if var ctx = self.activeCaptureConfig {
                ctx.photoData = data
                ctx.photoFinished = true
                self.pendingCaptures[id] = ctx
                self.activeCaptureConfig = nil
                self.finalizeCaptureIfReady(uniqueID: id)
            }
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
        duration: CMTime,
        photoDisplayTime: CMTime,
        resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        let id = resolvedSettings.uniqueID
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard var ctx = self.pendingCaptures[id] else {
                try? FileManager.default.removeItem(at: outputFileURL)
                return
            }
            if error == nil {
                ctx.liveMovieURL = outputFileURL
            } else {
                try? FileManager.default.removeItem(at: outputFileURL)
                ctx.liveMovieURL = nil
            }
            ctx.movieFinished = true
            self.pendingCaptures[id] = ctx
            self.finalizeCaptureIfReady(uniqueID: id)
        }
    }
}

// MARK: - AVCaptureFileOutputRecordingDelegate

extension CameraService: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        DispatchQueue.main.async {
            self.recordingTimer?.invalidate()
            self.recordingTimer = nil
            self.isRecording = false
            self.recordingSeconds = 0
        }

        if error == nil {
            saveVideoFile(at: outputFileURL)
        } else {
            try? FileManager.default.removeItem(at: outputFileURL)
        }
        activeTempVideoURL = nil
    }
}
