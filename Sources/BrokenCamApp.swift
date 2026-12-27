import SwiftUI

@main
struct BrokenCamApp: App {
    var body: some Scene {
        WindowGroup {
            DeadCameraView()
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }
}

/// Pure-black, completely unresponsive camera UI.
/// Never accesses AVFoundation or requests camera permissions.
struct DeadCameraView: View {
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.top, 8)
                    .padding(.horizontal, 18)

                // Pure black viewfinder area with inert zoom pills
                ZStack(alignment: .bottom) {
                    Color.black
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    zoomBar
                        .padding(.bottom, 16)
                }

                bottomControls
                    .padding(.top, 14)
                    .padding(.bottom, 22)
                    .background(Color.black)
            }
            .allowsHitTesting(false)
        }
    }

    private var topBar: some View {
        HStack {
            Image(systemName: "bolt.slash.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 32, height: 32)
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.3), lineWidth: 1)
                )

            Spacer()

            Image(systemName: "chevron.up")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 28, height: 28)
                .background(Color.white.opacity(0.14), in: Circle())

            Spacer()

            Image(systemName: "livephoto.slash")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 32, height: 32)
        }
    }

    private var zoomBar: some View {
        HStack(spacing: 12) {
            zoomPill("0.5", active: false)
            zoomPill("1×", active: true)
            zoomPill("2", active: false)
            zoomPill("3", active: false)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    private func zoomPill(_ label: String, active: Bool) -> some View {
        Text(label)
            .font(.system(size: active ? 13 : 11, weight: .semibold))
            .foregroundStyle(active ? Color.yellow : Color.white.opacity(0.85))
            .frame(width: active ? 34 : 26, height: active ? 34 : 26)
            .background(active ? Color.white.opacity(0.12) : Color.clear, in: Circle())
    }

    private var bottomControls: some View {
        VStack(spacing: 22) {
            // Mode carousel mathematically centered on PHOTO
            HStack(spacing: 0) {
                HStack(spacing: 20) {
                    Text("CINEMATIC")
                    Text("VIDEO")
                }
                .font(.system(size: 12, weight: .medium))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.72))
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 20)

                Text("PHOTO")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.yellow)
                    .fixedSize()

                HStack(spacing: 20) {
                    Text("PORTRAIT")
                    Text("PANO")
                }
                .font(.system(size: 12, weight: .medium))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.72))
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 20)
            }
            .frame(maxWidth: .infinity)
            .clipped()

            // Shutter row
            HStack {
                // Empty dark thumbnail placeholder
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 48, height: 48)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.white.opacity(0.15), lineWidth: 1)
                    )

                Spacer()

                // Inert shutter button
                ZStack {
                    Circle()
                        .stroke(Color.white, lineWidth: 4)
                        .frame(width: 74, height: 74)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 60, height: 60)
                }

                Spacer()

                // Camera flip icon
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 48, height: 48)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
            .padding(.horizontal, 28)
        }
    }
}
