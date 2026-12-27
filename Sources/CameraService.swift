import AVFoundation
import CoreImage
import Foundation
import Photos
import UIKit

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

    var sessionPreset: AVCaptureSession.Preset {
        switch self {
        case .hd30: return .hd1920x1080
        case .uhd30, .uhd60: return .hd4K3840x2160
        }
    }
}

final class CameraService: NSObject, ObservableObject {
    let session = AVCaptureSession()

    @Published private(set) var position: AVCaptureDevice.Position = .back
    @Published private(set) var isFrontAuthorized = false
    @Published private(set) var isRecording = false
    @Published private(set) var recordingSeconds = 0
    @Published private(set) var lastThumbnail: UIImage?
    @Published private(set) var flashPulse = false

    weak var volumeSlider: UISlider?
    var onVolumeShutter: (() -> Void)?

    private let sessionQueue = DispatchQueue(label: "com.brokencam.session")
    private let ciContext = CIContext()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var isConfiguredForFront = false
    private var isCapturingPhoto = false
    private var isTogglingCamera = false
    private var recordingTimer: Timer?
    private var activeTempVideoURL: URL?

    // Volume shutter state (active only on front camera)
    private var volumeObservation: NSKeyValueObservation?
    private var savedVolume: Float = 0.5
    private var didAdjustVolume = false
    private var ignoreVolumeTarget: Float?
    private var ignoreVolumeUntil: Date = .distantPast
    private var lastVolumeShutterAt: Date = .distantPast

    // Stored for processing the next captured selfie photo
    private var pendingAspect: AspectSetting = .fourThree
    private var pendingFilter: CameraFilter = .original
    private var pendingStyle: PhotoStylePreset = .standard
    private var desiredExposureBias: Float = 0.0
    private var desiredVideoPreset: AVCaptureSession.Preset = .hd1920x1080

    var isBackCamera: Bool { position == .back }

    override init() {
        super.init()
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        isFrontAuthorized = (status == .authorized)
        loadLatestLibraryThumbnailIfAuthorized()
    }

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

    @discardableResult
    func switchToPosition(_ target: AVCaptureDevice.Position) -> Bool {
        guard position != target else { return false }
        return toggleCamera()
    }

    @discardableResult
    func toggleCamera() -> Bool {
        // Debounce rapid Flip-button spam so AVCaptureSession never stalls
        guard !isTogglingCamera else { return false }
        isTogglingCamera = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.isTogglingCamera = false
        }

        if isRecording {
            stopRecording()
        }

        let nextPosition: AVCaptureDevice.Position = (position == .back) ? .front : .back
        position = nextPosition

        if nextPosition == .front {
            startFrontCameraIfPermitted()
        } else {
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
        let desired = quality.sessionPreset
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.desiredVideoPreset = desired
            guard self.isConfiguredForFront else { return }
            let fallback: AVCaptureSession.Preset = self.session.canSetSessionPreset(desired) ? desired : .high
            guard self.session.sessionPreset != fallback else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = fallback
            self.session.commitConfiguration()
        }
    }

    func handleDidEnterBackground() {
        if isRecording {
            stopRecording()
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

    // MARK: - Volume Button Shutter (Active in Foreground, Suppresses HUD)

    func startVolumeShutterObserver() {
        guard volumeObservation == nil else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            if audioInput != nil {
                try session.setCategory(.playAndRecord, options: [.mixWithOthers, .defaultToSpeaker])
            } else {
                try session.setCategory(.playback, options: [.mixWithOthers])
            }
            try session.setActive(true)
        } catch {
            // Best-effort only; ignore if audio session is busy.
        }

        savedVolume = session.outputVolume
        if volumeSlider != nil && (savedVolume <= 0.08 || savedVolume >= 0.92) {
            didAdjustVolume = true
            recenterVolume(to: 0.5)
        }

        volumeObservation = session.observe(\.outputVolume, options: [.old, .new]) { [weak self] _, change in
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

        // Prevent rapid double-triggers
        guard now.timeIntervalSince(lastVolumeShutterAt) > 0.25 else { return }
        lastVolumeShutterAt = now

        onVolumeShutter?()

        if volumeSlider != nil && (newVol <= 0.08 || newVol >= 0.92) {
            didAdjustVolume = true
            recenterVolume(to: 0.5)
        }
    }

    // MARK: - Capture Session Management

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
                        self.startVolumeShutterObserver()
                    }
                }
            }
        default:
            isFrontAuthorized = false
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

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configureFrontSessionIfNeeded() {
        if isConfiguredForFront {
            attachAudioInputIfAuthorized()
            return
        }

        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(desiredVideoPreset) ? desiredVideoPreset : .high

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
        if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }

        attachAudioInputIfAuthorized()

        if let connection = movieOutput.connection(with: .video) {
            applyPortraitOrientation(to: connection)
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = true
            }
        }
        if let connection = photoOutput.connection(with: .video) {
            applyPortraitOrientation(to: connection)
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = true
            }
        }

        session.commitConfiguration()
        isConfiguredForFront = true
    }

    private func attachAudioInputIfAuthorized() {
        guard audioInput == nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = AVCaptureDevice.default(for: .audio),
              let micInput = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(micInput) else { return }

        let shouldCommit = !isConfiguredForFront
        if !shouldCommit {
            session.beginConfiguration()
        }
        session.addInput(micInput)
        audioInput = micInput
        if !shouldCommit {
            session.commitConfiguration()
        }
    }

    private func applyPortraitOrientation(to connection: AVCaptureConnection) {
        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
    }

    // MARK: - Capture Photo (Front Camera Only)

    func captureSelfiePhoto(
        flash: FlashSetting,
        aspect: AspectSetting,
        filter: CameraFilter,
        style: PhotoStylePreset
    ) {
        guard position == .front, isFrontAuthorized, !isCapturingPhoto else { return }
        isCapturingPhoto = true
        pendingAspect = aspect
        pendingFilter = filter
        pendingStyle = style

        triggerShutterFlash()

        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else {
                DispatchQueue.main.async {
                    self?.isCapturingPhoto = false
                }
                return
            }

            let settings = AVCapturePhotoSettings()
            if self.photoOutput.supportedFlashModes.contains(flash.avFlashMode) {
                settings.flashMode = flash.avFlashMode
            }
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

    // MARK: - Record Video (Front Camera Only)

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
                  self.session.isRunning,
                  !self.movieOutput.isRecording else { return }

            self.attachAudioInputIfAuthorized()

            if let connection = self.movieOutput.connection(with: .video) {
                self.applyPortraitOrientation(to: connection)
                if connection.isVideoMirroringSupported {
                    connection.isVideoMirrored = true
                }
            }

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

    // MARK: - Image Processing & Photos Library Helpers

    private func processCapturedPhoto(_ data: Data) -> Data {
        let needsCrop = (pendingAspect != .fourThree)
        let needsFilter = (pendingFilter != .original)
        let needsStyle = (pendingStyle != .standard)
        guard needsCrop || needsFilter || needsStyle else { return data }

        guard var ciImage = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            return data
        }

        switch pendingStyle {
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

        switch pendingFilter {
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

        if needsCrop {
            let extent = ciImage.extent
            let targetRatio = pendingAspect.ratio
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

        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent),
              let jpegData = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.92) else {
            return data
        }
        return jpegData
    }

    private func savePhotoData(_ rawData: Data) {
        let finalData = processCapturedPhoto(rawData)
        if let image = UIImage(data: finalData) {
            DispatchQueue.main.async {
                self.lastThumbnail = image
            }
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: finalData, options: nil)
            }, completionHandler: nil)
        }
    }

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

// MARK: - AVCapturePhotoCaptureDelegate

extension CameraService: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        DispatchQueue.main.async {
            self.isCapturingPhoto = false
        }
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        savePhotoData(data)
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
