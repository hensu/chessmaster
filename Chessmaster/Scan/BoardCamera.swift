// Chessmaster — GPL-3.0-or-later
@preconcurrency import AVFoundation
import PhotosUI
import SwiftUI

/// Our own camera screen, because Apple's has no way to the photo library.
/// One tap takes the picture and hands it over; there is no "Use Photo" step.
struct BoardCameraScreen: View {
    /// The picture (nil = it couldn't be opened) and its source: camera or library.
    let onPhoto: (UIImage?, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var camera = BoardCamera()
    @State private var picked: PhotosPickerItem?
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 48, height: 48)
                }
                .accessibilityLabel("Close camera")
                Spacer()
            }
            .padding(.horizontal, 8)

            ZStack {
                switch camera.state {
                case .starting: Color.black
                case .ready: CameraPreview(session: camera.session)
                case .denied:
                    VStack(spacing: 16) {
                        Text("Camera access is off. Turn it on in Settings, or choose a photo.")
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .buttonStyle(.bordered)
                    }
                case .missing: Text("The camera isn't available. Choose a photo instead.")
                }
                if loading { ProgressView().tint(.white).controlSize(.large) }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, camera.state == .ready ? 0 : 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 14) {
                Text("Get all 64 squares in view")
                    .font(.subheadline.weight(.medium))
                HStack {
                    PhotosPicker(selection: $picked, matching: .images) {
                        VStack(spacing: 4) {
                            Image(systemName: "photo.on.rectangle").font(.title2)
                            Text("Library").font(.caption)
                        }
                        .frame(width: 76, height: 60)
                    }
                    .accessibilityLabel("Choose a photo")
                    .accessibilityIdentifier("scanChoosePhoto")
                    Spacer()
                    Button {
                        camera.capture { image in
                            onPhoto(image, "camera")
                            dismiss()
                        }
                    } label: {
                        Circle().fill(.white).frame(width: 64, height: 64)
                            .padding(5)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                            .opacity(camera.state == .ready && !camera.capturing ? 1 : 0.35)
                    }
                    .disabled(camera.state != .ready || camera.capturing)
                    .accessibilityLabel("Take photo")
                    Spacer()
                    Color.clear.frame(width: 76, height: 60)
                }
                Text("OpenAI reads the photo. We don't keep it.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .foregroundStyle(.white)
        .tint(.white)
        .background(.black)
        .statusBarHidden()
        .task { await camera.start() }
        .onDisappear { camera.stop() }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            loading = true
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                onPhoto(data.flatMap(UIImage.init(data:)), "library")
                dismiss()
            }
        }
    }
}

@Observable @MainActor
final class BoardCamera: NSObject, AVCapturePhotoCaptureDelegate {
    enum State { case starting, ready, denied, missing }
    private(set) var state = State.starting
    private(set) var capturing = false

    /// Set up and run on `queue` only; starting it blocks.
    @ObservationIgnored nonisolated(unsafe) let session = AVCaptureSession()
    @ObservationIgnored nonisolated(unsafe) private let output = AVCapturePhotoOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "board-camera")
    @ObservationIgnored private var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var done: ((UIImage) -> Void)?

    func start() async {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            state = .missing
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            state = .denied
            return
        }
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        let running = await withCheckedContinuation { result in
            queue.async { [session, output] in
                if session.inputs.isEmpty {
                    session.beginConfiguration()
                    session.sessionPreset = .photo
                    if let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) { session.addInput(input) }
                    if session.canAddOutput(output) { session.addOutput(output) }
                    session.commitConfiguration()
                }
                session.startRunning()
                result.resume(returning: session.isRunning && output.connection(with: .video) != nil)
            }
        }
        state = running ? .ready : .missing
    }

    func stop() {
        queue.async { [session] in session.stopRunning() }
    }

    func capture(_ done: @escaping (UIImage) -> Void) {
        guard state == .ready, !capturing else { return }
        capturing = true
        self.done = done
        // Upright whichever way the phone is held.
        if let angle = rotation?.videoRotationAngleForHorizonLevelCapture,
           let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
        output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        Task { @MainActor in
            capturing = false
            // A failed shot just leaves the camera open for another try.
            if let image = data.flatMap(UIImage.init(data:)) { done?(image) }
            done = nil
        }
    }
}

/// The whole picture, not a crop: what is on screen is what gets read.
private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        let layer = view.layer as? AVCaptureVideoPreviewLayer
        layer?.session = session
        layer?.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {}
}
