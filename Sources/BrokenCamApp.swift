import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

final class ShortcutRouter: ObservableObject {
    static let shared = ShortcutRouter()
    @Published var pendingAction: String?
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let type = options.shortcutItem?.type {
            ShortcutRouter.shared.pendingAction = type
        }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = ShortcutSceneDelegate.self
        return config
    }
}

final class ShortcutSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        ShortcutRouter.shared.pendingAction = shortcutItem.type
        completionHandler(true)
    }
}

@main
struct BrokenCamApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var camera = CameraService()
    @StateObject private var router = ShortcutRouter.shared

    var body: some Scene {
        WindowGroup {
            CameraMainView(camera: camera, router: router)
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

enum ControlsSubpanel: Equatable {
    case none
    case exposure
    case styles
    case filter
}

// MARK: - Main Camera View

struct CameraMainView: View {
    @ObservedObject var camera: CameraService
    @ObservedObject var router: ShortcutRouter

    @State private var mode: CameraMode = .photo
    @State private var flash: FlashSetting = .auto
    @State private var liveSetting: TriStateSetting = .auto
    @State private var nightSetting: TriStateSetting = .off
    @State private var aspect: AspectSetting = .fourThree
    @State private var timerSeconds: Int = 0
    @State private var exposureEV: Double = 0.0
    @State private var photoStyle: PhotoStylePreset = .standard
    @State private var activeFilter: CameraFilter = .original
    @State private var portraitLighting: PortraitLightingMode = .natural
    @State private var showLightingPicker = false
    @State private var depthEnabled = false
    @State private var apertureValue: Double = 2.8
    @State private var resolution: ResolutionPreset = .heif24

    @State private var countdownRemaining: Int = 0
    @State private var countdownTask: Task<Void, Never>?

    @State private var showControlsSheet = false
    @State private var controlsSheetDragOffset: CGFloat = 0
    @State private var controlsSubpanel: ControlsSubpanel = .none
    @State private var showApertureDial = false

    @State private var frontZoomedIn = false
    @State private var backZoomLabel = "1×"
    private let backZoomOptions = [".5", "1×", "2"]

    @State private var videoQualityIndex = 0

    @State private var shutterPressed = false
    @State private var flipRotation: Double = 0
    @State private var flipTransitionOpacity: Double = 0
    @State private var focusPoint: CGPoint?
    @State private var focusTask: Task<Void, Never>?
    @State private var exposureDragStartEV: Double?

    @State private var panoArrowMovesRight = true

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

            // Hidden MPVolumeView stays mounted so volume-button shutter never pops the system HUD
            HiddenCameraVolumeView { slider in
                camera.volumeSlider = slider
            }
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                topStatusCluster
                    .padding(.top, 14)
                    .padding(.bottom, 18)

                viewfinderArea
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()

                bottomArea
                    .background(Color.black)
            }

            // Frosted liquid-glass controls sheet matching screenshot
            if showControlsSheet && !camera.isRecording {
                controlsSheetOverlay
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(20)
            }
        }
        .onAppear {
            camera.onVolumeShutter = {
                handleShutterTap()
            }
            camera.startVolumeShutterObserver()
            syncPortraitSettings()
            applyShortcutIfPending(router.pendingAction)
        }
        .onChange(of: camera.position) { _ in
            focusPoint = nil
            exposureDragStartEV = nil
            showLightingPicker = false
            syncPortraitSettings()
        }
        .onChange(of: router.pendingAction) { action in
            applyShortcutIfPending(action)
        }
        .onChange(of: mode) { newMode in
            if let idx = CameraMode.allCases.firstIndex(of: newMode) {
                lastHoveredModeIndex = idx
            }
            showLightingPicker = false
            countdownTask?.cancel()
            countdownRemaining = 0
            if camera.isRecording {
                camera.stopRecording()
            }
            if camera.isPanoCapturing {
                camera.cancelPanoCapture()
            }
            if newMode != .photo && newMode != .portrait && newMode != .cinematic {
                withAnimation(.easeOut(duration: 0.18)) {
                    showApertureDial = false
                }
            }
            camera.setPipelineMode(isVideoStyle: newMode.isVideoStyle, isSloMo: newMode == .sloMo)
            if newMode == .video {
                camera.applyVideoQuality(VideoQualityPreset.allCases[videoQualityIndex])
            }
            syncPortraitSettings()
        }
        .onChange(of: depthEnabled) { _ in syncPortraitSettings() }
        .onChange(of: apertureValue) { _ in syncPortraitSettings() }
        .onChange(of: portraitLighting) { _ in syncPortraitSettings() }
        .onChange(of: activeFilter) { _ in syncPortraitSettings() }
        .onChange(of: photoStyle) { _ in syncPortraitSettings() }
    }

    private var isPortraitBlurActive: Bool {
        depthEnabled || mode == .portrait || mode == .cinematic
    }

    private func syncPortraitSettings() {
        camera.updateLivePortraitSettings(
            enabled: isPortraitBlurActive && camera.position == .front,
            aperture: apertureValue,
            lighting: portraitLighting,
            filter: activeFilter,
            style: photoStyle
        )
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
            } else if mode == .video {
                HStack(spacing: 22) {
                    flashTopButton
                    Button {
                        let all = VideoQualityPreset.allCases
                        videoQualityIndex = (videoQualityIndex + 1) % all.count
                        camera.applyVideoQuality(all[videoQualityIndex])
                        selectionHaptic.selectionChanged()
                    } label: {
                        Text(camera.activeVideoBadge)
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
                    Text(camera.activeSloMoBadge)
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
                    autoBadge.offset(x: 4, y: 2)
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
                Image(systemName: "moon.stars")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(nightSetting == .on ? Color.yellow : (nightSetting == .off ? Color.white.opacity(0.75) : Color.white))
                    .overlay {
                        if nightSetting == .off {
                            Rectangle()
                                .fill(Color.white)
                                .frame(width: 24, height: 1.6)
                                .rotationEffect(.degrees(45))
                        }
                    }
                if nightSetting == .auto {
                    autoBadge.offset(x: 4, y: 2)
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

    private var previewSaturation: Double {
        var sat = 1.0
        switch photoStyle {
        case .vibrant: sat *= 1.28
        case .standard, .richContrast, .warm, .cool: break
        }
        switch activeFilter {
        case .vivid: sat *= 1.38
        case .dramatic: sat *= 0.72
        case .mono, .silvertone, .noir: sat = 0.0
        case .original: break
        }
        return sat
    }

    private var previewContrast: Double {
        var c = 1.0
        switch photoStyle {
        case .richContrast: c *= 1.22
        default: break
        }
        switch activeFilter {
        case .vivid: c *= 1.1
        case .dramatic: c *= 1.28
        case .noir: c *= 1.35
        case .silvertone: c *= 1.08
        default: break
        }
        return c
    }

    private var previewBrightness: Double {
        var b = 0.0
        if photoStyle == .richContrast { b -= 0.02 }
        if nightSetting == .on { b += 0.08 }
        return b
    }

    private var viewfinderArea: some View {
        GeometryReader { geo in
            let targetWidth = geo.size.width
            let activeRatio = mode == .video ? (9.0 / 16.0) : aspect.ratio
            let frameHeight = min(geo.size.height, targetWidth / activeRatio)

            ZStack {
                // Live preview ONLY on front selfie camera; back camera stays 100% pure black.
                Group {
                    if camera.position == .front && camera.isFrontAuthorized {
                        ZStack {
                            CameraPreviewView(session: camera.session)
                                .saturation(previewSaturation)
                                .contrast(previewContrast)
                                .brightness(previewBrightness)
                                .overlay {
                                    if photoStyle == .warm {
                                        Color.orange.opacity(0.11).blendMode(.softLight)
                                    } else if photoStyle == .cool {
                                        Color.cyan.opacity(0.11).blendMode(.softLight)
                                    }
                                }

                            // Real-time neural Portrait segmentation blur + Stage Light overlay
                            if isPortraitBlurActive, let portraitImage = camera.portraitPreviewImage {
                                Image(uiImage: portraitImage)
                                    .resizable()
                                    .scaledToFill()
                                    .allowsHitTesting(false)
                            }
                        }
                        .scaleEffect(frontZoomedIn ? 1.28 : 1.0)
                        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: frontZoomedIn)
                    } else {
                        Color.black
                    }
                }
                .frame(width: targetWidth, height: frameHeight)
                .clipped()
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: aspect)

                Color.black
                    .opacity(flipTransitionOpacity)
                    .frame(width: targetWidth, height: frameHeight)
                    .allowsHitTesting(false)

                if camera.flashPulse {
                    Color.white.opacity(0.88)
                        .frame(width: targetWidth, height: frameHeight)
                        .allowsHitTesting(false)
                }

                if let point = focusPoint {
                    HStack(spacing: 8) {
                        Rectangle()
                            .stroke(Color.yellow, lineWidth: 1.5)
                            .frame(width: 68, height: 68)

                        VStack(spacing: 3) {
                            Image(systemName: "sun.max.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.yellow)
                            ZStack(alignment: .center) {
                                Rectangle()
                                    .fill(Color.yellow.opacity(0.45))
                                    .frame(width: 1.5, height: 52)
                                Circle()
                                    .fill(Color.yellow)
                                    .frame(width: 7, height: 7)
                                    .offset(y: CGFloat(-exposureEV / 2.0) * 22.0)
                            }
                        }
                        .frame(height: 68)
                    }
                    .position(x: min(max(point.x + 12, 46), targetWidth - 52), y: min(max(point.y, 44), frameHeight - 44))
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                if exposureDragStartEV == nil {
                                    exposureDragStartEV = exposureEV
                                }
                                let base = exposureDragStartEV ?? exposureEV
                                let clamped = min(max(base - Double(value.translation.height / 90.0), -2.0), 2.0)
                                camera.setExposureBias(Float(clamped))
                                exposureEV = clamped
                                extendFocusReticleTimer()
                            }
                            .onEnded { _ in
                                exposureDragStartEV = nil
                            }
                    )
                    .transition(.scale(scale: 1.18).combined(with: .opacity))
                }

                if countdownRemaining > 0 {
                    Text("\(countdownRemaining)")
                        .font(.system(size: 88, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 10)
                        .allowsHitTesting(false)
                }

                // Overlays & bottom zoom / lighting cube controls
                VStack {
                    if mode == .cinematic {
                        Text(String(format: "f %.1f", apertureValue))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.5), in: Capsule())
                            .overlay(Capsule().stroke(glassStroke, lineWidth: 0.8))
                            .padding(.top, 14)
                    }

                    Spacer()

                    if mode == .pano {
                        panoGuideOverlay
                            .padding(.bottom, 56)
                    } else if mode == .portrait {
                        VStack(spacing: 8) {
                            if showLightingPicker {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(PortraitLightingMode.allCases) { item in
                                            let selected = (item == portraitLighting)
                                            Button {
                                                portraitLighting = item
                                                selectionHaptic.selectionChanged()
                                            } label: {
                                                Text(item.rawValue)
                                                    .font(.system(size: 10, weight: .bold))
                                                    .tracking(0.5)
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 5)
                                                    .foregroundStyle(selected ? .black : .white)
                                                    .background(selected ? Color.yellow : Color.black.opacity(0.6), in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                }
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                            }

                            Button {
                                selectionHaptic.selectionChanged()
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    showLightingPicker.toggle()
                                }
                            } label: {
                                Text(portraitLighting.rawValue)
                                    .font(.system(size: 11, weight: .bold))
                                    .tracking(0.8)
                                    .foregroundStyle(.yellow)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(Color.black.opacity(0.5), in: Capsule())
                                    .overlay(Capsule().stroke(glassStroke, lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.bottom, 8)
                    }

                    if mode != .pano && !camera.isRecording {
                        ZStack {
                            viewfinderZoomControl

                            // Floating Portrait / Depth cube icon at bottom-right matching Screenshot 2
                            if depthEnabled || mode == .portrait {
                                HStack {
                                    Spacer()
                                    Button {
                                        selectionHaptic.selectionChanged()
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                            showApertureDial.toggle()
                                        }
                                    } label: {
                                        Image(systemName: "cube")
                                            .font(.system(size: 20, weight: .medium))
                                            .foregroundStyle(.yellow)
                                            .frame(width: 38, height: 38)
                                            .background(Color.black.opacity(0.42), in: Circle())
                                            .overlay(Circle().stroke(Color.yellow.opacity(0.7), lineWidth: 0.9))
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.trailing, 16)
                                }
                            }
                        }
                        .padding(.bottom, 14)
                    }
                }
                .frame(width: targetWidth, height: frameHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard camera.position == .front, camera.isFrontAuthorized else { return }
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
            HStack(spacing: 10) {
                ForEach(backZoomOptions, id: \.self) { label in
                    let isActive = backZoomLabel == label
                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                            backZoomLabel = label
                        }
                        selectionHaptic.selectionChanged()
                    } label: {
                        Text(label)
                            .font(.system(size: isActive ? 13 : 12, weight: .semibold))
                            .foregroundStyle(isActive ? Color(red: 1.0, green: 0.84, blue: 0.04) : Color.white.opacity(0.92))
                            .frame(width: 36, height: 36)
                            .background(isActive ? Color.white.opacity(0.16) : Color.clear, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
        }
    }

    private var panoGuideOverlay: some View {
        VStack(spacing: 12) {
            GeometryReader { geo in
                ZStack(alignment: panoArrowMovesRight ? .leading : .trailing) {
                    Rectangle()
                        .fill(Color.black.opacity(0.55))
                        .frame(height: 64)

                    // Real stitched Panorama preview strip filling in as you pan
                    if let strip = camera.panoPreviewStrip {
                        Image(uiImage: strip)
                            .resizable()
                            .scaledToFill()
                            .frame(width: max(8, geo.size.width * camera.panoProgress), height: 64)
                            .clipped()
                    }

                    Rectangle()
                        .fill(Color.yellow)
                        .frame(height: 1.5)

                    HStack {
                        if !panoArrowMovesRight { Spacer() }
                        Image(systemName: panoArrowMovesRight ? "arrow.right" : "arrow.left")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.6), radius: 3)
                            .padding(.horizontal, 14)
                            .offset(x: panoArrowMovesRight
                                    ? camera.panoProgress * max(0, geo.size.width - 70)
                                    : -camera.panoProgress * max(0, geo.size.width - 70))
                        if panoArrowMovesRight { Spacer() }
                    }
                }
            }
            .frame(height: 64)
            .clipped()
            .onTapGesture {
                guard !camera.isPanoCapturing else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    panoArrowMovesRight.toggle()
                }
            }

            Text(camera.isPanoCapturing ? "Keep the arrow on the center line" : "Move iPhone continuously when taking a Panorama")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
    }

    // MARK: - Frosted Liquid-Glass Controls Sheet (Screenshot 1)

    private var controlsSheetOverlay: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.28)
                .ignoresSafeArea()
                .onTapGesture {
                    dismissControlsSheet()
                }

            VStack(spacing: 0) {
                // Grabber pill
                Capsule()
                    .fill(Color.white.opacity(0.45))
                    .frame(width: 40, height: 4)
                    .padding(.top, 10)
                    .padding(.bottom, 18)

                // Subpanel (when Exposure / Styles / Filter is tapped)
                if controlsSubpanel != .none {
                    controlsSubpanelView
                        .padding(.horizontal, 20)
                        .padding(.bottom, 18)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Exact 3x3 + centered Resolution grid from Screenshot 1
                VStack(spacing: 22) {
                    HStack(spacing: 0) {
                        controlGridTile(label: "FLASH", active: flash == .on) {
                            Image(systemName: flash.systemImage)
                                .font(.system(size: 26, weight: .medium))
                        } action: {
                            flash = flash.next
                        }

                        controlGridTile(label: "LIVE", active: liveSetting == .on) {
                            ZStack(alignment: .bottomTrailing) {
                                Image(systemName: liveSetting == .off ? "livephoto.slash" : "livephoto")
                                    .font(.system(size: 27, weight: .regular))
                                if liveSetting == .auto {
                                    autoBadge.offset(x: 5, y: 2)
                                }
                            }
                        } action: {
                            liveSetting = liveSetting.next
                        }

                        controlGridTile(label: "ASPECT", active: aspect != .fourThree) {
                            ZStack {
                                Image(systemName: "viewfinder")
                                    .font(.system(size: 30, weight: .light))
                                Text(aspect.rawValue)
                                    .font(.system(size: 10, weight: .bold))
                            }
                        } action: {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                aspect = aspect.next
                            }
                        }
                    }

                    HStack(spacing: 0) {
                        controlGridTile(label: "TIMER", active: timerSeconds > 0) {
                            ZStack {
                                Image(systemName: "timer")
                                    .font(.system(size: 27, weight: .light))
                                if timerSeconds == 0 {
                                    Rectangle()
                                        .fill(Color.white)
                                        .frame(width: 28, height: 1.6)
                                        .rotationEffect(.degrees(45))
                                } else {
                                    Text("\(timerSeconds)s")
                                        .font(.system(size: 9, weight: .heavy))
                                        .padding(2)
                                        .background(Color.black.opacity(0.65), in: Capsule())
                                        .offset(y: 12)
                                }
                            }
                        } action: {
                            timerSeconds = (timerSeconds == 0) ? 3 : (timerSeconds == 3 ? 10 : 0)
                        }

                        controlGridTile(label: "EXPOSURE", active: abs(exposureEV) > 0.05 || controlsSubpanel == .exposure) {
                            VStack(spacing: 0) {
                                Image(systemName: "plusminus")
                                    .font(.system(size: 25, weight: .regular))
                                if abs(exposureEV) > 0.05 {
                                    Text(String(format: "%+.1f", exposureEV))
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.yellow)
                                }
                            }
                        } action: {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                controlsSubpanel = (controlsSubpanel == .exposure) ? .none : .exposure
                            }
                        }

                        controlGridTile(label: "STYLES", active: photoStyle != .standard || controlsSubpanel == .styles) {
                            Image(systemName: "square.stack.3d.up")
                                .font(.system(size: 24, weight: .light))
                        } action: {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                controlsSubpanel = (controlsSubpanel == .styles) ? .none : .styles
                            }
                        }
                    }

                    HStack(spacing: 0) {
                        controlGridTile(label: "FILTER", active: activeFilter != .original || controlsSubpanel == .filter) {
                            Image(systemName: "camera.filters")
                                .font(.system(size: 25, weight: .light))
                        } action: {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                controlsSubpanel = (controlsSubpanel == .filter) ? .none : .filter
                            }
                        }

                        controlGridTile(label: "DEPTH", active: depthEnabled) {
                            Image(systemName: "f.cursive")
                                .font(.system(size: 26, weight: .regular))
                                .overlay {
                                    if !depthEnabled {
                                        Rectangle()
                                            .fill(Color.white)
                                            .frame(width: 24, height: 1.6)
                                            .rotationEffect(.degrees(45))
                                    }
                                }
                        } action: {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                depthEnabled.toggle()
                                showApertureDial = depthEnabled
                            }
                        }

                        controlGridTile(label: "NIGHT MODE", active: nightSetting == .on) {
                            ZStack(alignment: .bottomTrailing) {
                                Image(systemName: "moon.stars")
                                    .font(.system(size: 24, weight: .light))
                                    .overlay {
                                        if nightSetting == .off {
                                            Rectangle()
                                                .fill(Color.white)
                                                .frame(width: 28, height: 1.6)
                                                .rotationEffect(.degrees(45))
                                        }
                                    }
                                if nightSetting == .auto {
                                    autoBadge.offset(x: 4, y: 2)
                                }
                            }
                        } action: {
                            nightSetting = nightSetting.next
                        }
                    }

                    // Bottom centered RESOLUTION button
                    controlGridTile(label: "RESOLUTION", active: resolution != .heif24) {
                        VStack(spacing: 0) {
                            Text(resolution.topLabel)
                                .font(.system(size: 16, weight: .semibold))
                            Text(resolution.bottomLabel)
                                .font(.system(size: 14, weight: .medium))
                        }
                    } action: {
                        resolution = resolution.next
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 30)
            }
            .frame(maxWidth: .infinity)
            .background(
                ZStack {
                    Color.black.opacity(0.45)
                    Rectangle().fill(.ultraThinMaterial)
                        .opacity(0.68)
                }
                .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 36, style: .continuous)
                    .stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.32), Color.white.opacity(0.08), Color.white.opacity(0.18)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
            )
            .padding(.horizontal, 6)
            .offset(y: max(0, controlsSheetDragOffset))
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { value in
                        controlsSheetDragOffset = value.translation.height
                    }
                    .onEnded { value in
                        if value.translation.height > 70 || value.predictedEndTranslation.height > 140 {
                            dismissControlsSheet()
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.84)) {
                                controlsSheetDragOffset = 0
                            }
                        }
                    }
            )
        }
    }

    private func controlGridTile<Icon: View>(
        label: String,
        active: Bool,
        @ViewBuilder icon: () -> Icon,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            selectionHaptic.selectionChanged()
            action()
        } label: {
            VStack(spacing: 8) {
                icon()
                    .foregroundStyle(active ? Color(red: 1.0, green: 0.84, blue: 0.04) : Color.white)
                    .frame(width: 68, height: 68)
                    .background(Color.black.opacity(0.46), in: Circle())
                    .overlay(
                        Circle().stroke(
                            active ? Color(red: 1.0, green: 0.84, blue: 0.04).opacity(0.6) : Color.white.opacity(0.1),
                            lineWidth: active ? 1.2 : 0.6
                        )
                    )

                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(active ? Color(red: 1.0, green: 0.84, blue: 0.04) : Color.white.opacity(0.92))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var controlsSubpanelView: some View {
        switch controlsSubpanel {
        case .exposure:
            VStack(spacing: 6) {
                Text(String(format: "EXPOSURE %+.1f EV", exposureEV))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.yellow)
                Slider(value: $exposureEV, in: -2.0...2.0, step: 0.1)
                    .tint(.yellow)
                    .onChange(of: exposureEV) { newValue in
                        camera.setExposureBias(Float(newValue))
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .styles:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotoStylePreset.allCases) { preset in
                        let selected = (photoStyle == preset)
                        Button {
                            photoStyle = preset
                            selectionHaptic.selectionChanged()
                        } label: {
                            Text(preset.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .foregroundStyle(selected ? .black : .white)
                                .background(selected ? Color.yellow : Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

        case .filter:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(CameraFilter.allCases) { filter in
                        let selected = (activeFilter == filter)
                        Button {
                            activeFilter = filter
                            selectionHaptic.selectionChanged()
                        } label: {
                            Text(filter.rawValue)
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .foregroundStyle(selected ? .black : .white)
                                .background(selected ? Color.yellow : Color.white.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

        case .none:
            EmptyView()
        }
    }

    private func dismissControlsSheet() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
            showControlsSheet = false
            controlsSheetDragOffset = 0
            controlsSubpanel = .none
        }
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
                        depthEnabled.toggle()
                        showApertureDial = depthEnabled
                    }
                } label: {
                    let isOn = depthEnabled || showApertureDial
                    Image(systemName: "f.cursive")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(isOn ? Color(red: 1.0, green: 0.84, blue: 0.04) : Color.white)
                        .frame(width: 46, height: 46)
                        .background(glassCircleBackground(highlighted: isOn))
                }
                .buttonStyle(.plain)
                .opacity(showsApertureButton && !camera.isRecording ? 1 : 0)
                .allowsHitTesting(showsApertureButton && !camera.isRecording)

                Spacer()

                shutterButton

                Spacer()

                Button {
                    selectionHaptic.selectionChanged()
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        controlsSheetDragOffset = 0
                        showControlsSheet = true
                    }
                } label: {
                    sixDotGridIcon
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(glassCircleBackground(highlighted: false))
                }
                .buttonStyle(.plain)
                .opacity(showsControlsButton && !camera.isRecording ? 1 : 0)
                .allowsHitTesting(showsControlsButton && !camera.isRecording)
            }
            .padding(.horizontal, 34)
            .padding(.top, 20)

            // Lower Row: Circular Thumbnail (opens real Photos) | Glass Mode Slider | Circular Flip Button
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
                    guard camera.toggleCamera() else { return }
                    impactHaptic.impactOccurred()
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                        flipRotation += 180
                    }
                    flipTransitionOpacity = 0.9
                    withAnimation(.easeOut(duration: 0.24).delay(0.08)) {
                        flipTransitionOpacity = 0
                    }
                    frontZoomedIn = false
                    focusPoint = nil
                    exposureDragStartEV = nil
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
                Circle()
                    .stroke(Color.white.opacity(0.28), lineWidth: 1.5)
                    .frame(width: 78, height: 78)
                    .background(Color.white.opacity(0.08), in: Circle())

                if mode == .pano && camera.isPanoCapturing {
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
                DragGesture(minimumDistance: 12)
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

    private var glassStroke: some ShapeStyle {
        LinearGradient(
            colors: [Color.white.opacity(0.38), Color.white.opacity(0.08), Color.white.opacity(0.24)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private func glassCircleBackground(highlighted: Bool) -> some View {
        let strokeColor: AnyShapeStyle = highlighted
            ? AnyShapeStyle(Color(red: 1.0, green: 0.84, blue: 0.04))
            : AnyShapeStyle(glassStroke)
        return Circle()
            .fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.14), Color.white.opacity(0.08)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(Circle().stroke(strokeColor, lineWidth: highlighted ? 1.15 : 0.9))
    }

    // MARK: - Actions

    private func applyShortcutIfPending(_ action: String?) {
        guard let action else { return }
        router.pendingAction = nil
        switch action {
        case "com.brokencam.selfie":
            mode = .photo
            camera.switchToPosition(.front)
        case "com.brokencam.video":
            mode = .video
            camera.applyVideoQuality(VideoQualityPreset.allCases[videoQualityIndex])
        case "com.brokencam.portrait":
            mode = .portrait
        default:
            break
        }
    }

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
        withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
            focusPoint = point
        }
        extendFocusReticleTimer()
    }

    private func extendFocusReticleTimer() {
        focusTask?.cancel()
        focusTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(1600))
            } catch {
                return
            }
            withAnimation(.easeOut(duration: 0.25)) {
                focusPoint = nil
            }
        }
    }

    private func handleShutterTap() {
        shutterPressed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            shutterPressed = false
        }

        // Back camera intentionally remains completely dead black & saves nothing,
        // while the shutter button still physically depresses like a real phone.
        guard camera.position == .front, camera.isFrontAuthorized else {
            return
        }

        if mode == .pano {
            impactHaptic.impactOccurred()
            camera.togglePanoCapture(moveRight: panoArrowMovesRight, filter: activeFilter, style: photoStyle)
            return
        }

        if mode.isVideoStyle {
            impactHaptic.impactOccurred()
            camera.toggleSelfieRecording()
            return
        }

        let liveOn = (liveSetting != .off) && !isPortraitBlurActive && (resolution != .raw12)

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
                        camera.captureSelfiePhoto(
                            flash: flash,
                            aspect: aspect,
                            filter: activeFilter,
                            style: photoStyle,
                            resolution: resolution,
                            liveEnabled: liveOn,
                            applyPortraitDepth: isPortraitBlurActive,
                            aperture: apertureValue,
                            lighting: portraitLighting
                        )
                    } else {
                        countdownRemaining = remaining
                    }
                }
            }
        } else {
            camera.captureSelfiePhoto(
                flash: flash,
                aspect: aspect,
                filter: activeFilter,
                style: photoStyle,
                resolution: resolution,
                liveEnabled: liveOn,
                applyPortraitDepth: isPortraitBlurActive,
                aperture: apertureValue,
                lighting: portraitLighting
            )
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

/// Invisible MPVolumeView kept in the view hierarchy so volume-button shutter hides the iOS HUD.
struct HiddenCameraVolumeView: UIViewRepresentable {
    let onSliderReady: (UISlider) -> Void

    func makeUIView(context: Context) -> CameraVolumeContainerView {
        let view = CameraVolumeContainerView()
        view.onSliderReady = onSliderReady
        return view
    }

    func updateUIView(_ uiView: CameraVolumeContainerView, context: Context) {
        uiView.onSliderReady = onSliderReady
        uiView.reportSliderIfNeeded()
    }
}

final class CameraVolumeContainerView: MPVolumeView {
    var onSliderReady: ((UISlider) -> Void)?
    private weak var reportedSlider: UISlider?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        alpha = 0.01
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reportSliderIfNeeded()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportSliderIfNeeded()
    }

    func reportSliderIfNeeded() {
        guard reportedSlider == nil, let slider = findSlider(in: self) else { return }
        reportedSlider = slider
        let callback = onSliderReady
        DispatchQueue.main.async {
            callback?(slider)
        }
    }

    private func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for subview in view.subviews {
            if let found = findSlider(in: subview) { return found }
        }
        return nil
    }
}
