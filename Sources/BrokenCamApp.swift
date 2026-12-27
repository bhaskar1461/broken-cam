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

// MARK: - Modes & Settings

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

enum TriStateSetting: String, CaseIterable {
    case auto = "Auto"
    case on = "On"
    case off = "Off"

    var next: TriStateSetting {
        switch self {
        case .auto: return .on
        case .on: return .off
        case .off: return .auto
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
    @State private var flash: FlashSetting = .auto
    @State private var liveSetting: TriStateSetting = .auto
    @State private var nightSetting: TriStateSetting = .auto
    @State private var aspect: AspectSetting = .fourThree
    @State private var timerSeconds: Int = 0
    @State private var countdownRemaining: Int = 0
    @State private var countdownTask: Task<Void, Never>?

    @State private var showControlsPanel = false
    @State private var showApertureDial = false
    @State private var apertureValue: Double = 2.8

    @State private var frontZoomedIn = false
    @State private var backZoomLabel = "1×"
    private let backZoomOptions = ["0.5", "1×", "2", "3"]

    @State private var videoQualityIndex = 0
    private let videoQualities = ["HD · 30", "4K · 30", "4K · 60"]

    @State private var shutterPressed = false
    @State private var flipRotation: Double = 0
    @State private var flipTransitionOpacity: Double = 0
    @State private var focusPoint: CGPoint?
    @State private var focusTask: Task<Void, Never>?

    @State private var panoArrowMovesRight = true
    @State private var panoActive = false

    @State private var modeDragOffset: CGFloat = 0
    @State private var lastHoveredModeIndex: Int = 4

    private let modeSpacing: CGFloat = 20
    private let modeFontSize: CGFloat = 12.5
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let impactHaptic = UIImpactFeedbackGenerator(style: .light)

    private var modeMetrics: (widths: [CGFloat], offsetsFromCenter: [CGFloat], totalWidth: CGFloat) {
        let font = UIFont.systemFont(ofSize: modeFontSize, weight: .semibold)
        let widths = CameraMode.allCases.map { item -> CGFloat in
            let size = (item.rawValue as NSString).size(withAttributes: [.font: font])
            return ceil(size.width) + 2
        }
        let total = widths.reduce(0, +) + modeSpacing * CGFloat(max(0, widths.count - 1))
        var cursor: CGFloat = 0
        var offsets: [CGFloat] = []
        for w in widths {
            let center = cursor + w / 2.0
            offsets.append(center - total / 2.0)
            cursor += w + modeSpacing
        }
        return (widths, offsets, total)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topStatusCluster
                    .padding(.top, 16)
                    .padding(.bottom, 22)

                viewfinderArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                bottomArea
                    .background(Color.black)
            }
        }
        .onChange(of: mode) { newMode in
            if let idx = CameraMode.allCases.firstIndex(of: newMode) {
                lastHoveredModeIndex = idx
            }
            panoActive = false
            countdownTask?.cancel()
            countdownRemaining = 0
            if camera.isRecording {
                camera.stopRecording()
            }
            if newMode != .photo && newMode != .portrait && newMode != .cinematic {
                withAnimation(.easeOut(duration: 0.18)) {
                    showApertureDial = false
                }
            }
        }
    }

    // MARK: - Top Compact Icon Cluster

    private var topStatusCluster: some View {
        ZStack {
            if camera.isRecording {
                HStack(spacing: 7) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                    Text(formatDuration(camera.recordingSeconds))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.3), in: Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else if mode == .video {
                HStack(spacing: 22) {
                    flashTopButton
                    Button {
                        videoQualityIndex = (videoQualityIndex + 1) % videoQualities.count
                        selectionHaptic.selectionChanged()
                    } label: {
                        Text(videoQualities[videoQualityIndex])
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    nightTopButton
                }
            } else if mode == .sloMo {
                HStack(spacing: 22) {
                    flashTopButton
                    Text("HD · 240")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.95))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
            } else {
                HStack(spacing: 24) {
                    flashTopButton
                    liveTopButton
                    nightTopButton
                }
            }
        }
        .frame(height: 30)
        .animation(.easeInOut(duration: 0.2), value: camera.isRecording)
    }

    private var flashTopButton: some View {
        Button {
            flash = flash.next
            selectionHaptic.selectionChanged()
        } label: {
            Image(systemName: flash.systemImage)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(flash == .on ? Color.yellow : (flash == .off ? Color.white.opacity(0.55) : Color.white))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }

    private var liveTopButton: some View {
        Button {
            liveSetting = liveSetting.next
            selectionHaptic.selectionChanged()
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: liveSetting == .off ? "livephoto.slash" : "livephoto")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(liveSetting == .on ? Color.yellow : (liveSetting == .off ? Color.white.opacity(0.55) : Color.white))
                if liveSetting == .auto {
                    autoBadge
                        .offset(x: 4, y: 2)
                }
            }
            .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }

    private var nightTopButton: some View {
        Button {
            nightSetting = nightSetting.next
            selectionHaptic.selectionChanged()
        } label: {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: nightSetting == .off ? "moon.fill" : "moon.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(nightSetting == .on ? Color.yellow : (nightSetting == .off ? Color.white.opacity(0.45) : Color.white))
                    .overlay {
                        if nightSetting == .off {
                            Rectangle()
                                .fill(Color.white.opacity(0.85))
                                .frame(width: 22, height: 2)
                                .rotationEffect(.degrees(-45))
                        }
                    }
                if nightSetting == .auto {
                    autoBadge
                        .offset(x: 4, y: 2)
                }
            }
            .frame(width: 28, height: 28)
        }
        .buttonStyle(.plain)
    }

    private var autoBadge: some View {
        Text("A")
            .font(.system(size: 8.5, weight: .heavy))
            .foregroundStyle(.black)
            .frame(width: 12, height: 12)
            .background(Color.white, in: Circle())
    }

    // MARK: - Viewfinder

    private var viewfinderArea: some View {
        GeometryReader { geo in
            let targetWidth = geo.size.width
            let activeRatio = mode == .video ? (9.0 / 16.0) : aspect.ratio
            let frameHeight = min(geo.size.height, targetWidth / activeRatio)

            ZStack {
                // Real live preview ONLY for front selfie camera; back camera stays pure black.
                Group {
                    if camera.position == .front && camera.isFrontAuthorized {
                        CameraPreviewView(session: camera.session)
                            .scaleEffect(frontZoomedIn ? 1.28 : 1.0)
                            .animation(.spring(response: 0.34, dampingFraction: 0.84), value: frontZoomedIn)
                    } else {
                        Color.black
                    }
                }
                .frame(width: targetWidth, height: frameHeight)
                .clipped()

                // Flip transition veil
                Color.black
                    .opacity(flipTransitionOpacity)
                    .frame(width: targetWidth, height: frameHeight)
                    .allowsHitTesting(false)

                // White shutter blink on selfie photo capture
                if camera.flashPulse {
                    Color.white.opacity(0.88)
                        .frame(width: targetWidth, height: frameHeight)
                        .allowsHitTesting(false)
                }

                // Tap-to-focus yellow reticle (selfie only)
                if let point = focusPoint {
                    Rectangle()
                        .stroke(Color.yellow, lineWidth: 1.5)
                        .frame(width: 68, height: 68)
                        .position(point)
                        .allowsHitTesting(false)
                        .transition(.scale(scale: 1.25).combined(with: .opacity))
                }

                // Self-timer countdown number
                if countdownRemaining > 0 {
                    Text("\(countdownRemaining)")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 10)
                        .allowsHitTesting(false)
                }

                // Mode-specific overlays & floating bottom viewfinder toggle
                VStack {
                    if mode == .cinematic {
                        Text(String(format: "f %.1f", apertureValue))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(glassFill, in: Capsule())
                            .overlay(Capsule().stroke(glassStroke, lineWidth: 0.8))
                            .padding(.top, 14)
                    }

                    Spacer()

                    if mode == .pano {
                        panoGuideOverlay
                            .padding(.bottom, 56)
                    } else if mode == .portrait {
                        Text("NATURAL LIGHT")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(glassFill, in: Capsule())
                            .overlay(Capsule().stroke(glassStroke, lineWidth: 0.8))
                            .padding(.bottom, 8)
                    }

                    if mode != .pano && !camera.isRecording {
                        viewfinderZoomControl
                            .padding(.bottom, 14)
                    }
                }
                .frame(width: targetWidth, height: frameHeight)

                // Floating controls popup overlay (when 6-dot grid tapped)
                if showControlsPanel && !camera.isRecording {
                    VStack {
                        Spacer()
                        controlsGlassPanel
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                    }
                    .frame(width: targetWidth, height: frameHeight)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard camera.position == .front, camera.isFrontAuthorized else { return }
                showControlsPanel = false
                triggerFocusReticle(at: location)
            }
            .gesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        if value.translation.width < -35 {
                            stepMode(by: 1)
                        } else if value.translation.width > 35 {
                            stepMode(by: -1)
                        }
                    }
            )
        }
    }

    @ViewBuilder
    private var viewfinderZoomControl: some View {
        if camera.position == .front {
            // Exact iOS 26 selfie wide/crop circular toggle button
            Button {
                selectionHaptic.selectionChanged()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    frontZoomedIn.toggle()
                }
            } label: {
                Image(systemName: frontZoomedIn ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.black.opacity(0.35), in: Circle())
                    .background(.ultraThinMaterial.opacity(0.45), in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
        } else {
            // Rear zoom pills (viewfinder remains pitch black)
            HStack(spacing: 8) {
                ForEach(backZoomOptions, id: \.self) { label in
                    let isActive = backZoomLabel == label
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                            backZoomLabel = label
                        }
                        selectionHaptic.selectionChanged()
                    } label: {
                        Text(label)
                            .font(.system(size: isActive ? 12 : 11, weight: .semibold))
                            .foregroundStyle(isActive ? Color.yellow : Color.white.opacity(0.9))
                            .frame(width: isActive ? 34 : 28, height: isActive ? 34 : 28)
                            .background(isActive ? Color.white.opacity(0.18) : Color.clear, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(glassFill, in: Capsule())
            .overlay(Capsule().stroke(glassStroke, lineWidth: 0.8))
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

    // MARK: - Glass Controls Overlay Panel (6-dot grid button)

    private var controlsGlassPanel: some View {
        HStack(spacing: 16) {
            panelItem(icon: flash.systemImage, label: flash.rawValue.capitalized, active: flash == .on) {
                flash = flash.next
            }
            panelItem(icon: liveSetting == .off ? "livephoto.slash" : "livephoto", label: liveSetting.rawValue, active: liveSetting == .on) {
                liveSetting = liveSetting.next
            }
            panelItem(icon: "moon.fill", label: nightSetting.rawValue, active: nightSetting == .on) {
                nightSetting = nightSetting.next
            }
            panelItem(icon: "aspectratio", label: aspect.rawValue, active: aspect != .fourThree) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    aspect = aspect.next
                }
            }
            panelItem(icon: "timer", label: timerSeconds == 0 ? "Off" : "\(timerSeconds)s", active: timerSeconds > 0) {
                timerSeconds = timerSeconds == 0 ? 3 : (timerSeconds == 3 ? 10 : 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .background(.ultraThinMaterial.opacity(0.4), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(glassStroke, lineWidth: 0.9)
        )
    }

    private func panelItem(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            selectionHaptic.selectionChanged()
            action()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(active ? Color.yellow : Color.white.opacity(0.9))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Area (Shutter Row + Liquid-Glass Mode Slider Row)

    private var showsApertureButton: Bool {
        mode == .photo || mode == .portrait || mode == .cinematic
    }

    private var showsControlsButton: Bool {
        mode != .pano
    }

    private var bottomArea: some View {
        VStack(spacing: 20) {
            if showApertureDial && showsApertureButton && !camera.isRecording {
                apertureDial
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Upper Row: f | Shutter | 6-dot controls grid
            HStack {
                Button {
                    selectionHaptic.selectionChanged()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showControlsPanel = false
                        showApertureDial.toggle()
                    }
                } label: {
                    Image(systemName: "f.cursive")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(showApertureDial ? Color.yellow : Color.white)
                        .frame(width: 46, height: 46)
                        .background(glassCircleBackground(highlighted: showApertureDial))
                }
                .buttonStyle(.plain)
                .opacity(showsApertureButton && !camera.isRecording ? 1 : 0)
                .allowsHitTesting(showsApertureButton && !camera.isRecording)

                Spacer()

                shutterButton

                Spacer()

                Button {
                    selectionHaptic.selectionChanged()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        showApertureDial = false
                        showControlsPanel.toggle()
                    }
                } label: {
                    sixDotGridIcon
                        .foregroundStyle(showControlsPanel ? Color.yellow : Color.white)
                        .frame(width: 46, height: 46)
                        .background(glassCircleBackground(highlighted: showControlsPanel))
                }
                .buttonStyle(.plain)
                .opacity(showsControlsButton && !camera.isRecording ? 1 : 0)
                .allowsHitTesting(showsControlsButton && !camera.isRecording)
            }
            .padding(.horizontal, 34)
            .padding(.top, 20)

            // Lower Row: Circular Thumbnail (opens real Photos) | Floating Glass Mode Slider | Circular Flip Button
            HStack(spacing: 14) {
                Button {
                    openPhotosApp()
                } label: {
                    Group {
                        if let thumb = camera.lastThumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.white.opacity(0.1)
                        }
                    }
                    .frame(width: 46, height: 46)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 0.8))
                }
                .buttonStyle(.plain)

                liquidGlassModeSlider
                    .frame(maxWidth: .infinity)

                Button {
                    impactHaptic.impactOccurred()
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                        flipRotation += 180
                    }
                    flipTransitionOpacity = 0.9
                    withAnimation(.easeOut(duration: 0.24).delay(0.08)) {
                        flipTransitionOpacity = 0
                    }
                    frontZoomedIn = false
                    camera.toggleCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(flipRotation))
                        .frame(width: 46, height: 46)
                        .background(glassCircleBackground(highlighted: false))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
    }

    private var apertureDial: some View {
        VStack(spacing: 6) {
            Text(String(format: "f %.1f", apertureValue))
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.yellow)
            Slider(value: $apertureValue, in: 1.4...16.0, step: 0.1)
                .tint(.yellow)
                .padding(.horizontal, 36)
        }
        .padding(.top, 8)
    }

    private var sixDotGridIcon: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Circle().frame(width: 4, height: 4)
                Circle().frame(width: 4, height: 4)
                Circle().frame(width: 4, height: 4)
            }
            HStack(spacing: 4) {
                Circle().frame(width: 4, height: 4)
                Circle().frame(width: 4, height: 4)
                Circle().frame(width: 4, height: 4)
            }
        }
    }

    private var shutterButton: some View {
        Button {
            handleShutterTap()
        } label: {
            ZStack {
                // Outer sleek dark-glass ring matching screenshot
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 1.5)
                    .frame(width: 78, height: 78)
                    .background(Color.white.opacity(0.08), in: Circle())

                // Inner shutter shape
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
                        .frame(width: 62, height: 62)
                } else {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 64, height: 64)
                }
            }
            .scaleEffect(shutterPressed ? 0.91 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.65), value: shutterPressed)
            .animation(.easeInOut(duration: 0.16), value: camera.isRecording)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Liquid-Glass Pill Mode Slider

    private var liquidGlassModeSlider: some View {
        let all = CameraMode.allCases
        let activeIdx = all.firstIndex(of: mode) ?? 4
        let metrics = modeMetrics
        let activeOffset = metrics.offsetsFromCenter[activeIdx]
        let trackOffset = -activeOffset + modeDragOffset
        let pillWidth = metrics.widths[activeIdx] + 30

        return Capsule()
            .fill(Color(red: 0.09, green: 0.09, blue: 0.1))
            .overlay {
                // Raised dark-glass capsule tightly hugging the active mode label
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: pillWidth, height: 38)
                    .overlay(
                        Capsule()
                            .stroke(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.38), Color.white.opacity(0.06), Color.white.opacity(0.22)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.85
                            )
                    )
                    .animation(.spring(response: 0.3, dampingFraction: 0.86), value: mode)
            }
            .overlay {
                // Tightly spaced variable-width track smoothly dissolving into both capsule edges
                HStack(spacing: modeSpacing) {
                    ForEach(Array(all.enumerated()), id: \.element.id) { idx, item in
                        let isActive = idx == activeIdx
                        Button {
                            if item != mode {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                                    mode = item
                                }
                                selectionHaptic.selectionChanged()
                            }
                        } label: {
                            Text(item.rawValue)
                                .font(.system(size: modeFontSize, weight: .semibold))
                                .tracking(0.3)
                                .foregroundStyle(isActive ? Color(red: 1.0, green: 0.84, blue: 0.04) : Color.white.opacity(0.84))
                                .lineLimit(1)
                                .frame(width: metrics.widths[idx], height: 46)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .offset(x: trackOffset)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black.opacity(0.15), location: 0.08),
                            .init(color: .black, location: 0.24),
                            .init(color: .black, location: 0.76),
                            .init(color: .black.opacity(0.15), location: 0.92),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
            }
            .overlay(
                Capsule()
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.18), Color.white.opacity(0.05), Color.white.opacity(0.12)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.7
                    )
            )
            .frame(height: 46)
            .clipShape(Capsule())
            .contentShape(Capsule())
            .highPriorityGesture(
                DragGesture(minimumDistance: 5)
                    .onChanged { value in
                        modeDragOffset = value.translation.width
                        let targetCenter = activeOffset - value.translation.width
                        let nearest = nearestModeIndex(to: targetCenter, in: metrics.offsetsFromCenter)
                        if nearest != lastHoveredModeIndex {
                            lastHoveredModeIndex = nearest
                            selectionHaptic.selectionChanged()
                        }
                    }
                    .onEnded { value in
                        let predictedCenter = activeOffset - value.predictedEndTranslation.width
                        let target = nearestModeIndex(to: predictedCenter, in: metrics.offsetsFromCenter)
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                            modeDragOffset = 0
                            mode = all[target]
                        }
                        lastHoveredModeIndex = target
                    }
            )
    }

    private func nearestModeIndex(to target: CGFloat, in offsets: [CGFloat]) -> Int {
        var bestIdx = 0
        var bestDist = abs(offsets[0] - target)
        for i in 1..<offsets.count {
            let d = abs(offsets[i] - target)
            if d < bestDist {
                bestDist = d
                bestIdx = i
            }
        }
        return bestIdx
    }

    // MARK: - Glass Styling Helpers

    private var glassFill: some ShapeStyle {
        LinearGradient(
            colors: [Color.white.opacity(0.14), Color.white.opacity(0.08)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var glassStroke: some ShapeStyle {
        LinearGradient(
            colors: [Color.white.opacity(0.38), Color.white.opacity(0.08), Color.white.opacity(0.24)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func glassCircleBackground(highlighted: Bool) -> some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: highlighted
                        ? [Color.white.opacity(0.24), Color.white.opacity(0.12)]
                        : [Color.white.opacity(0.14), Color.white.opacity(0.08)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(Circle().stroke(glassStroke, lineWidth: 0.9))
    }

    // MARK: - Actions

    private func openPhotosApp() {
        guard let url = URL(string: "photos-redirect://") else { return }
        UIApplication.shared.open(url)
    }

    private func stepMode(by offset: Int) {
        let all = CameraMode.allCases
        guard let idx = all.firstIndex(of: mode) else { return }
        let next = min(max(idx + offset, 0), all.count - 1)
        guard next != idx else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            mode = all[next]
        }
        selectionHaptic.selectionChanged()
    }

    private func triggerFocusReticle(at point: CGPoint) {
        focusTask?.cancel()
        withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
            focusPoint = point
        }
        focusTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(900))
            } catch {
                return
            }
            withAnimation(.easeOut(duration: 0.25)) {
                focusPoint = nil
            }
        }
    }

    private func handleShutterTap() {
        // Back camera intentionally remains completely dead / unresponsive.
        guard camera.position == .front, camera.isFrontAuthorized else { return }

        shutterPressed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            shutterPressed = false
        }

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
