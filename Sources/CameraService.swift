import AVFoundation
import Foundation
import Photos
import UIKit

enum FlashSetting: String, CaseIterable {
    case off
    case auto
    case on

    var next: FlashSetting {
        switch self {
        case .off: return .auto
        case .auto: return .on
        case .on: return .off
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "bolt.slash.fill"
        case .auto: return "bolt.badge.a.fill"
        case .on: return "bolt.fill"
        }
    }

    var avFlashMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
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

    private let sessionQueue = DispatchQueue(label: "com.brokencam.session")
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()

    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var isConfiguredForFront = false
    private var isCapturingPhoto = false
    private var recordingTimer: Timer?
    private var activeTempVideoURL: URL?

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

    func toggleCamera() {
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
    }

    func handleDidEnterBackground() {
        if isRecording {
            stopRecording()
        }
        stopSession()
    }

    func handleDidBecomeActive() {
        loadLatestLibraryThumbnailIfAuthorized()
        if position == .front {
            startFrontCameraIfPermitted()
        }
    }

    func startFrontCameraIfPermitted() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            isFrontAuthorized = true
            sessionQueue.async { [weak self] in
                guard let self else { return }
                self.configureFrontSessionIfNeeded()
                guard !self.session.isRunning else { return }
                self.session.startRunning()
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
            attachAudioInputIfAuthorized()
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .high

        // Remove any previous inputs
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

    func captureSelfiePhoto(flash: FlashSetting) {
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

    // MARK: - Photos Library Helpers

    private func savePhotoData(_ data: Data) {
        if let image = UIImage(data: data) {
            DispatchQueue.main.async {
                self.lastThumbnail = image
            }
        }

        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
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

    private func loadLatestLibraryThumbnailIfAuthorized() {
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
