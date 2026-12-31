import AVFoundation
import SwiftUI
import UIKit

// MARK: - Main Camera View

struct CameraView: View {
    @StateObject private var camera = CameraManager()
    @State private var showFlashOverlay = false
    @State private var showLastPhotoSheet = false
    @State private var wasHorizonLevel = false

    private let levelHaptic = UIImpactFeedbackGenerator(style: .light)
    private let shutterHaptic = UIImpactFeedbackGenerator(style: .medium)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch camera.status {
            case .idle, .running:
                liveCameraInterface
            case .cameraPermissionDenied:
                permissionDeniedView
            case .unavailable(let reason):
                unavailableView(reason: reason)
            }
        }
        .onAppear {
            levelHaptic.prepare()
            shutterHaptic.prepare()
            camera.start()
        }
        .onDisappear {
            camera.stop()
        }
        .sheet(isPresented: $showLastPhotoSheet) {
            if let image = camera.lastCapturedThumbnail {
                LastPhotoPreviewSheet(image: image)
            }
        }
    }

    // MARK: Live Camera Interface

    private var liveCameraInterface: some View {
        ZStack {
            // 1. Full-screen live camera preview
            CameraPreviewView(session: camera.session)
                .ignoresSafeArea()

            // 2. Subtle 3x3 Rule-of-Thirds composition grid
            RuleOfThirdsGrid()
                .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            // 3. Center horizon-level line (turns yellow when level)
            HorizonLevelIndicator(
                rollAngleDegrees: camera.sceneAnalyzer.rollAngleDegrees,
                isLevel: camera.sceneAnalyzer.isHorizonLevel
            )
            .allowsHitTesting(false)
            .onChange(of: camera.sceneAnalyzer.isHorizonLevel) { _, isLevel in
                if isLevel && !wasHorizonLevel {
                    levelHaptic.impactOccurred(intensity: 0.55)
                }
                wasHorizonLevel = isLevel
            }

            // 4. Shutter capture flash feedback
            if showFlashOverlay {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 5. Minimal Top & Bottom Controls Overlay
            VStack(spacing: 0) {
                topStatusArea
                    .padding(.top, 16)

                Spacer()

                if let banner = camera.statusBannerMessage {
                    Text(banner)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                bottomControlBar
                    .padding(.bottom, 28)
            }
            .animation(.easeInOut(duration: 0.2), value: camera.statusBannerMessage)
        }
    }

    // MARK: Top AI Scene Pill Badge

    private var topStatusArea: some View {
        HStack(spacing: 8) {
            Image(systemName: camera.sceneAnalyzer.currentResult.mode.symbolName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(badgeAccentColor)

            Text(camera.sceneAnalyzer.currentResult.mode.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)

            if camera.sceneAnalyzer.currentResult.mode == .nightMode && camera.sceneAnalyzer.isDeviceBraced {
                Image(systemName: "scope")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.yellow)
                    .accessibilityLabel("Braced stability detected")
            }

            if camera.isProcessingPhoto {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(0.75)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: camera.sceneAnalyzer.currentResult.mode)
    }

    private var badgeAccentColor: Color {
        switch camera.sceneAnalyzer.currentResult.mode {
        case .smartAuto: return .white
        case .portraitAuto: return .yellow
        case .actionFreeze: return .orange
        case .nightMode: return .indigo
        case .macro: return .green
        case .hazeClear: return .cyan
        }
    }

    // MARK: Bottom Control Bar (Optical Zoom Pills + Thumbnail + Shutter + Flip)

    private var bottomControlBar: some View {
        VStack(spacing: 22) {
            // Quick optical zoom pills (0.5x / 1x / 2x / 3x) — rear camera only
            if !camera.isFrontCamera && camera.availableZoomPresets.count > 1 {
                HStack(spacing: 10) {
                    ForEach(camera.availableZoomPresets) { preset in
                        let isSelected = (camera.activeZoomPreset == preset)
                        Button {
                            camera.selectZoomPreset(preset)
                        } label: {
                            Text(preset.rawValue)
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? .yellow : .white)
                                .frame(width: 42, height: 32)
                                .background(
                                    isSelected
                                        ? Color.black.opacity(0.65)
                                        : Color.black.opacity(0.32),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            isSelected ? Color.yellow.opacity(0.85) : Color.white.opacity(0.2),
                                            lineWidth: isSelected ? 1.25 : 0.75
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial.opacity(0.75), in: Capsule())
            }

            // Main action row: Last Photo Thumbnail | Large Shutter Button | Front/Rear Flip
            HStack {
                // Last saved photo thumbnail
                Button {
                    if camera.lastCapturedThumbnail != nil {
                        showLastPhotoSheet = true
                    }
                } label: {
                    Group {
                        if let thumb = camera.lastCapturedThumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.white.opacity(0.12)
                                .overlay(
                                    Image(systemName: "photo")
                                        .font(.title3)
                                        .foregroundStyle(.white.opacity(0.55))
                                )
                        }
                    }
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.35), lineWidth: 1.25)
                    )
                }
                .disabled(camera.lastCapturedThumbnail == nil)

                Spacer()

                // Large zero-effort shutter button
                Button {
                    triggerShutter()
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(Color.white, lineWidth: 4)
                            .frame(width: 78, height: 78)

                        Circle()
                            .fill(camera.isCapturing ? Color.yellow : Color.white)
                            .frame(width: 64, height: 64)
                            .scaleEffect(camera.isCapturing ? 0.88 : 1.0)
                            .animation(.easeOut(duration: 0.12), value: camera.isCapturing)
                    }
                }
                .disabled(camera.isCapturing)
                .accessibilityLabel("Capture photo")

                Spacer()

                // Front / Rear camera flip button
                Button {
                    camera.flipCamera()
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.25), lineWidth: 1)
                        )
                }
                .accessibilityLabel("Switch front and rear camera")
            }
            .padding(.horizontal, 34)
        }
    }

    private func triggerShutter() {
        shutterHaptic.impactOccurred()
        withAnimation(.easeInOut(duration: 0.08)) {
            showFlashOverlay = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) {
            withAnimation(.easeOut(duration: 0.14)) {
                showFlashOverlay = false
            }
        }
        camera.capturePhoto()
    }

    // MARK: Graceful Permission & Error Views

    private var permissionDeniedView: some View {
        VStack(spacing: 18) {
            Image(systemName: "camera.fill")
                .font(.system(size: 48))
                .foregroundStyle(.yellow)

            Text("Camera Access Needed")
                .font(.title2.bold())
                .foregroundStyle(.white)

            Text("ProAutoCam needs access to your iPhone camera to analyze scenes and capture photos automatically.")
                .font(.body)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.yellow)
            .foregroundStyle(.black)
        }
    }

    private func unavailableView(reason: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44))
                .foregroundStyle(.orange)

            Text("Camera Unavailable")
                .font(.title3.bold())
                .foregroundStyle(.white)

            Text(reason)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }
}

// MARK: - AVCaptureVideoPreviewLayer SwiftUI Bridge

private struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        if uiView.videoPreviewLayer.session !== session {
            uiView.videoPreviewLayer.session = session
        }
    }

    final class PreviewContainerView: UIView {
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }

        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}

// MARK: - Subtle 3x3 Composition Grid

private struct RuleOfThirdsGrid: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let col1 = rect.width / 3
        let col2 = col1 * 2
        let row1 = rect.height / 3
        let row2 = row1 * 2

        path.move(to: CGPoint(x: col1, y: 0))
        path.addLine(to: CGPoint(x: col1, y: rect.height))

        path.move(to: CGPoint(x: col2, y: 0))
        path.addLine(to: CGPoint(x: col2, y: rect.height))

        path.move(to: CGPoint(x: 0, y: row1))
        path.addLine(to: CGPoint(x: rect.width, y: row1))

        path.move(to: CGPoint(x: 0, y: row2))
        path.addLine(to: CGPoint(x: rect.width, y: row2))

        return path
    }
}

// MARK: - Thin Center Horizon Level Indicator

private struct HorizonLevelIndicator: View {
    let rollAngleDegrees: Double
    let isLevel: Bool

    var body: some View {
        ZStack {
            // Fixed center reference ticks
            HStack(spacing: 120) {
                Rectangle()
                    .fill(Color.white.opacity(0.45))
                    .frame(width: 12, height: 1)
                Rectangle()
                    .fill(Color.white.opacity(0.45))
                    .frame(width: 12, height: 1)
            }

            // Rotating horizon line — turns yellow when level
            Rectangle()
                .fill(isLevel ? Color.yellow : Color.white.opacity(0.75))
                .frame(width: isLevel ? 104 : 84, height: isLevel ? 1.8 : 1.0)
                .rotationEffect(.degrees(isLevel ? 0 : -rollAngleDegrees))
                .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.85), value: rollAngleDegrees)
                .animation(.easeInOut(duration: 0.15), value: isLevel)
        }
    }
}

// MARK: - Last Saved Photo Preview Sheet

private struct LastPhotoPreviewSheet: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            }
            .navigationTitle("Last Capture")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(.yellow)
                }
            }
        }
    }
}
