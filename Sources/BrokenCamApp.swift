import AVFoundation
import SwiftUI
import UIKit

@main
struct BrokenCamApp: App {
    @StateObject private var camera = CameraService()

    var body: some Scene {
        WindowGroup {
            CameraMainView(camera: camera)
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
                .onAppear {
                    camera.requestCameraPermissionOnLaunch()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    camera.handleDidEnterBackground()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    camera.handleDidBecomeActive()
                }
        }
    }
}

// MARK: - Camera Modes & Aspect Ratio

enum CameraMode: String, CaseIterable, Identifiable {
    case timeLapse = "TIME-LAPSE"
    case sloMo = "SLO-MO"
    case cinematic = "CINEMATIC"
    case video = "VIDEO"
    case photo = "PHOTO"
    case portrait = "PORTRAIT"
    case pano = "PANO"

    var id: String { rawValue }

    var isVideoStyle: Bool {
        switch self {
        case .timeLapse, .sloMo, .cinematic, .video:
            return true
        case .photo, .portrait, .pano:
            return false
        }
    }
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

// MARK: - Main Camera View

struct CameraMainView: View {
    @ObservedObject var camera: CameraService

    @State private var mode: CameraMode = .photo
    @State private var flash: FlashSetting = .off
    @State private var aspect: AspectSetting = .fourThree
    @State private var timerSeconds: Int = 0
    @State private var countdownRemaining: Int = 0
    @State private var countdownTask: Task<Void, Never>?

    @State private var showDrawer = false
    @State private var selectedZoom = "1×"
    @State private var flipRotation: Double = 0
    @State private var showThumbnailSheet = false
    @State private var livePhotoOff = true

    @State private var videoQualityIndex = 0
    private let videoQualities = ["HD · 30", "4K · 30", "4K · 60"]
    private let backZoomOptions = ["0.5", "1×", "2", "3"]
    private let frontZoomOptions = ["0.7×", "1×"]

    @State private var panoArrowMovesRight = true
    @State private var panoActive = false

    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let impactHaptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.top, 8)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)

                // Viewfinder container
                viewfinderArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                // Expandable options drawer (when ^ is tapped)
                if showDrawer && !camera.isRecording {
                    optionsDrawer
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Bottom modes + shutter
                bottomControls
                    .padding(.top, 12)
                    .padding(.bottom, 22)
                    .background(Color.black)
            }
        }
        .sheet(isPresented: $showThumbnailSheet) {
            LatestPhotoSheet(image: camera.lastThumbnail)
        }
        .onChange(of: mode) { _ in
            panoActive = false
            countdownTask?.cancel()
            countdownRemaining = 0
            if camera.isRecording {
                camera.stopRecording()
            }
            if mode == .video || mode == .sloMo || mode == .cinematic || mode == .timeLapse {
                selectedZoom = "1×"
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        ZStack {
            if camera.isRecording {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                    Text(formatDuration(camera.recordingSeconds))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.red.opacity(0.28), in: Capsule())
            } else {
                HStack {
                    Button {
                        flash = flash.next
                        selectionHaptic.selectionChanged()
                    } label: {
                        Image(systemName: flash.systemImage)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(flash == .off ? Color.white.opacity(0.8) : Color.yellow)
                            .frame(width: 32, height: 32)
                            .overlay(
                                Circle()
                                    .stroke(flash == .off ? Color.white.opacity(0.35) : Color.yellow, lineWidth: 1)
                            )
                    }

                    Spacer()

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showDrawer.toggle()
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .rotationEffect(.degrees(showDrawer ? 180 : 0))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.16), in: Circle())
                    }

                    Spacer()

                    if mode == .video {
                        Button {
                            videoQualityIndex = (videoQualityIndex + 1) % videoQualities.count
                            selectionHaptic.selectionChanged()
                        } label: {
                            Text(videoQualities[videoQualityIndex])
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.9))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.14), in: Capsule())
                        }
                    } else if mode == .sloMo {
                        Text("HD · 240")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    } else if mode == .cinematic {
                        Text("1080 · 30")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    } else {
                        Button {
                            livePhotoOff.toggle()
                            selectionHaptic.selectionChanged()
                        } label: {
                            Image(systemName: livePhotoOff ? "livephoto.slash" : "livephoto")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(livePhotoOff ? Color.white.opacity(0.75) : Color.yellow)
                                .frame(width: 32, height: 32)
                        }
                    }
                }
            }
        }
        .frame(height: 36)
    }

    // MARK: - Viewfinder

    private var viewfinderArea: some View {
        GeometryReader { geo in
            let targetWidth = geo.size.width
            let ratioHeight = min(geo.size.height, targetWidth / aspect.ratio)

            ZStack {
                // Live front preview ONLY when flipped to selfie camera; back camera stays pure black.
                if camera.position == .front && camera.isFrontAuthorized {
                    CameraPreviewView(session: camera.session)
                        .frame(width: targetWidth, height: mode == .video ? geo.size.height : ratioHeight)
                        .clipped()
                } else {
                    Color.black
                        .frame(width: targetWidth, height: mode == .video ? geo.size.height : ratioHeight)
                }

                // Subtle white blink on front selfie capture
                if camera.flashPulse {
                    Color.white.opacity(0.85)
                        .frame(width: targetWidth, height: ratioHeight)
                        .allowsHitTesting(false)
                }

                // Self-timer countdown overlay (front camera)
                if countdownRemaining > 0 {
                    Text("\(countdownRemaining)")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(radius: 10)
                }

                // Mode-specific viewfinder overlays
                VStack {
                    if mode == .cinematic {
                        HStack(spacing: 4) {
                            Image(systemName: "f.cursive")
                                .font(.system(size: 12, weight: .bold))
                            Text("2.8")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .padding(.top, 12)
                    }

                    Spacer()

                    if mode == .pano {
                        panoGuideOverlay
                            .padding(.bottom, 54)
                    }

                    if mode == .portrait {
                        Text("NATURAL LIGHT")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(.bottom, 8)
                    }

                    if mode != .pano && !camera.isRecording {
                        zoomBar
                            .padding(.bottom, 14)
                    }
                }
                .frame(width: targetWidth, height: mode == .video ? geo.size.height : ratioHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        let all = CameraMode.allCases
                        guard let idx = all.firstIndex(of: mode) else { return }
                        if value.translation.width < -35 && idx < all.count - 1 {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                mode = all[idx + 1]
                            }
                            selectionHaptic.selectionChanged()
                        } else if value.translation.width > 35 && idx > 0 {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                mode = all[idx - 1]
                            }
                            selectionHaptic.selectionChanged()
                        }
                    }
            )
        }
    }

    private var panoGuideOverlay: some View {
        VStack(spacing: 12) {
            ZStack {
                Rectangle()
                    .fill(Color.black.opacity(0.45))
                    .frame(height: 62)

                Rectangle()
                    .fill(Color.yellow)
                    .frame(height: 1.5)

                HStack {
                    if !panoArrowMovesRight { Spacer() }
                    Image(systemName: panoArrowMovesRight ? "arrow.right" : "arrow.left")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                    if panoArrowMovesRight { Spacer() }
                }
            }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    panoArrowMovesRight.toggle()
                }
            }

            Text(panoActive ? "Keep the arrow on the center line" : "Move iPhone continuously when taking a Panorama")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
    }

    private var zoomBar: some View {
        let options = (camera.position == .front) ? frontZoomOptions : backZoomOptions
        return HStack(spacing: 10) {
            ForEach(options, id: \.self) { label in
                let isActive = (selectedZoom == label) || (!options.contains(selectedZoom) && label == "1×")
                Button {
                    selectedZoom = label
                    selectionHaptic.selectionChanged()
                } label: {
                    Text(label)
                        .font(.system(size: isActive ? 12 : 11, weight: .semibold))
                        .foregroundStyle(isActive ? Color.yellow : Color.white.opacity(0.9))
                        .frame(width: isActive ? 34 : 28, height: isActive ? 34 : 28)
                        .background(isActive ? Color.white.opacity(0.16) : Color.clear, in: Circle())
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.45), in: Capsule())
    }

    // MARK: - Options Drawer

    private var optionsDrawer: some View {
        HStack(spacing: 28) {
            drawerButton(icon: flash.systemImage, label: flash.rawValue.capitalized, active: flash != .off) {
                flash = flash.next
            }
            drawerButton(icon: "aspectratio", label: aspect.rawValue, active: aspect != .fourThree) {
                aspect = aspect.next
            }
            drawerButton(icon: "timer", label: timerSeconds == 0 ? "Off" : "\(timerSeconds)s", active: timerSeconds > 0) {
                timerSeconds = (timerSeconds == 0) ? 3 : (timerSeconds == 3 ? 10 : 0)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.06))
    }

    private func drawerButton(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            selectionHaptic.selectionChanged()
            action()
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(active ? Color.yellow : Color.white.opacity(0.85))
        }
    }

    // MARK: - Bottom Controls

    private var bottomControls: some View {
        VStack(spacing: 18) {
            // Scrollable centered mode strip
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 20) {
                            Spacer()
                                .frame(width: max(0, geo.size.width / 2 - 42))

                            ForEach(CameraMode.allCases) { item in
                                Button {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                        mode = item
                                    }
                                    selectionHaptic.selectionChanged()
                                } label: {
                                    Text(item.rawValue)
                                        .font(.system(size: 12, weight: mode == item ? .bold : .medium))
                                        .tracking(0.6)
                                        .foregroundStyle(mode == item ? Color.yellow : Color.white.opacity(0.75))
                                        .fixedSize()
                                }
                                .id(item)
                            }

                            Spacer()
                                .frame(width: max(0, geo.size.width / 2 - 42))
                        }
                    }
                    .onAppear {
                        proxy.scrollTo(mode, anchor: .center)
                    }
                    .onChange(of: mode) { newMode in
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            proxy.scrollTo(newMode, anchor: .center)
                        }
                    }
                }
            }
            .frame(height: 24)

            // Shutter row
            HStack {
                // Gallery thumbnail button
                Button {
                    showThumbnailSheet = true
                } label: {
                    Group {
                        if let thumb = camera.lastThumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.white.opacity(0.08)
                        }
                    }
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.white.opacity(0.2), lineWidth: 1)
                    )
                }

                Spacer()

                // Shutter button (works on selfie camera, completely inert on back camera)
                Button(action: handleShutterTap) {
                    shutterGraphic
                }
                .buttonStyle(.plain)

                Spacer()

                // Flip camera button (switches between dead back camera and live selfie camera)
                Button {
                    impactHaptic.impactOccurred()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) {
                        flipRotation += 180
                    }
                    selectedZoom = "1×"
                    camera.toggleCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(flipRotation))
                        .frame(width: 48, height: 48)
                        .background(Color.white.opacity(0.15), in: Circle())
                }
            }
            .padding(.horizontal, 28)
        }
    }

    private var shutterGraphic: some View {
        ZStack {
            Circle()
                .stroke(Color.white, lineWidth: 4)
                .frame(width: 74, height: 74)

            if mode == .pano && panoActive {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 30, height: 30)
            } else if camera.isRecording {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.red)
                    .frame(width: 30, height: 30)
            } else if mode.isVideoStyle {
                Circle()
                    .fill(Color.red)
                    .frame(width: 60, height: 60)
            } else {
                Circle()
                    .fill(Color.white)
                    .frame(width: 60, height: 60)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: camera.isRecording)
    }

    private func handleShutterTap() {
        // Back camera intentionally remains completely dead / unresponsive.
        guard camera.position == .front, camera.isFrontAuthorized else { return }

        if mode == .pano {
            panoActive.toggle()
            impactHaptic.impactOccurred()
            return
        }

        if mode.isVideoStyle {
            impactHaptic.impactOccurred()
            camera.toggleSelfieRecording()
            return
        }

        if timerSeconds > 0 {
            countdownTask?.cancel()
            let total = timerSeconds
            countdownRemaining = total
            countdownTask = Task { @MainActor in
                for remaining in stride(from: total - 1, through: 0, by: -1) {
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        return
                    }
                    if remaining == 0 {
                        countdownRemaining = 0
                        camera.captureSelfiePhoto(flash: flash)
                    } else {
                        countdownRemaining = remaining
                    }
                }
            }
        } else {
            camera.captureSelfiePhoto(flash: flash)
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Live Preview Layer

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        if let connection = uiView.previewLayer.connection {
            if #available(iOS 17.0, *) {
                if connection.isVideoRotationAngleSupported(90) {
                    connection.videoRotationAngle = 90
                }
            } else if connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
        }
    }
}

final class PreviewContainerView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        layer as! AVCaptureVideoPreviewLayer
    }
}

// MARK: - Gallery Preview Sheet

private struct LatestPhotoSheet: View {
    let image: UIImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Text("No Photos")
                        .foregroundStyle(.secondary)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color.black, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
    }
}
