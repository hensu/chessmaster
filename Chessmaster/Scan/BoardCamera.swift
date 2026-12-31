// Chessmaster — GPL-3.0-or-later
@preconcurrency import AVFoundation
import ChessDomain
import PhotosUI
import SwiftUI

/// Our own camera screen. It finds the board in the live picture (on the phone,
/// see BoardFinder), says how to hold the phone, and takes the photo by itself;
/// the shutter and the library are there too. No "Use Photo" step.
struct BoardCameraScreen: View {
    /// The picture (nil = it couldn't be opened) and its source: auto, camera or library.
    let onPhoto: (UIImage?, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var camera = BoardCamera()
    @State private var picked: PhotosPickerItem?
    @State private var showLibrary = false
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
                case .ready: viewfinder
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
                Text("Takes the photo by itself, or tap the button")
                    .font(.subheadline.weight(.medium))
                    .opacity(camera.state == .ready ? 1 : 0)
                HStack {
                    Button { showLibrary = true } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "photo.on.rectangle").font(.title2)
                            Text("Library").font(.caption)
                        }
                        .frame(width: 76, height: 60)
                    }
                    .accessibilityLabel("Choose a photo")
                    .accessibilityIdentifier("scanChoosePhoto")
                    Spacer()
                    Button { shoot("camera") } label: {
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
        .photosPicker(isPresented: $showLibrary, selection: $picked, matching: .images)
        .onChange(of: camera.hint) { _, hint in
            if hint == .shoot, !showLibrary, !loading { shoot("auto") }
        }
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

    private func shoot(_ source: String) {
        camera.capture { image in
            if source == "auto" { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            onPhoto(image, source)
            dismiss()
        }
    }

    private var viewfinder: some View {
        let good = camera.hint == .hold || camera.hint == .shoot
        return ZStack(alignment: .top) {
            #if DEBUG
            if let still = camera.still { Image(uiImage: still).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity) } else { CameraPreview(session: camera.session) }
            #else
            CameraPreview(session: camera.session)
            #endif
            BoardOutline(corners: camera.corners, picture: camera.pictureSize)
                .stroke(good ? .green : .white, style: StrokeStyle(lineWidth: 4, lineJoin: .round))
                .opacity(camera.corners.isEmpty ? 0 : 1)
            Text(camera.hint.text)
                .font(.headline)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(good ? AnyShapeStyle(.green) : AnyShapeStyle(.black.opacity(0.65)), in: Capsule())
                .padding(12)
                .accessibilityIdentifier("scanHint")
        }
        .clipped()
        .onChange(of: camera.hint) { _, hint in
            // The same help for a player who can't see the outline.
            if hint != .shoot { AccessibilityNotification.Announcement(hint.text).post() }
        }
    }
}

/// The board's edge, drawn over a picture that is fitted into the view.
private struct BoardOutline: Shape {
    let corners: [BoardFinder.Point]
    let picture: CGSize

    func path(in rect: CGRect) -> Path {
        guard corners.count == 4, picture.width > 0 else { return Path() }
        let fit = AVMakeRect(aspectRatio: picture, insideRect: rect)
        return Path { path in
            path.addLines(corners.map { CGPoint(x: fit.minX + $0.x * fit.width, y: fit.minY + $0.y * fit.height) })
            path.closeSubpath()
        }
    }
}

@Observable @MainActor
final class BoardCamera: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum State { case starting, ready, denied, missing }
    private(set) var state = State.starting
    private(set) var capturing = false
    /// How to hold the phone; `.shoot` when the photo should be taken now.
    private(set) var hint = BoardGuide.Hint.search
    /// The board in the live picture, 0 to 1 across and down; empty = none.
    private(set) var corners: [BoardFinder.Point] = []
    private(set) var pictureSize = CGSize.zero

    /// Set up and run on `queue` only; starting it blocks.
    @ObservationIgnored nonisolated(unsafe) let session = AVCaptureSession()
    @ObservationIgnored nonisolated(unsafe) private let output = AVCapturePhotoOutput()
    @ObservationIgnored nonisolated(unsafe) private let video = AVCaptureVideoDataOutput()
    @ObservationIgnored private let queue = DispatchQueue(label: "board-camera")
    @ObservationIgnored private let finderQueue = DispatchQueue(label: "board-finder", qos: .userInitiated)
    /// Used on `finderQueue` only.
    @ObservationIgnored nonisolated(unsafe) private var guide = BoardGuide()
    @ObservationIgnored nonisolated(unsafe) private var lastLook = 0.0
    @ObservationIgnored nonisolated(unsafe) private var device: AVCaptureDevice?
    @ObservationIgnored private var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var done: ((UIImage) -> Void)?

    func start() async {
        #if DEBUG
        if let path = Self.stillPath { return await playStill(path) }
        #endif
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            state = .missing
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            state = .denied
            return
        }
        self.device = device
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        let running = await withCheckedContinuation { result in
            queue.async { [self, session, output, video] in
                if session.inputs.isEmpty {
                    session.beginConfiguration()
                    session.sessionPreset = .photo
                    if let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) { session.addInput(input) }
                    if session.canAddOutput(output) { session.addOutput(output) }
                    // Without it the camera still works, only not by itself.
                    if session.canAddOutput(video) {
                        video.alwaysDiscardsLateVideoFrames = true
                        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                        video.setSampleBufferDelegate(self, queue: finderQueue)
                        session.addOutput(video)
                        // Upright, like the screen: the app is portrait only.
                        if let connection = video.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                            connection.videoRotationAngle = 90
                        }
                    }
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

    // MARK: - Looking for the board

    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        // Ten looks a second are plenty, and keep the phone cool.
        guard time - lastLook >= 0.09, let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        lastLook = time
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return }
        look(base.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetWidthOfPlane(image, 0), CVPixelBufferGetHeightOfPlane(image, 0),
             stride: CVPixelBufferGetBytesPerRowOfPlane(image, 0), at: time)
    }

    nonisolated private func look(_ pixels: UnsafePointer<UInt8>, _ width: Int, _ height: Int, stride: Int, at time: Double) {
        let (small, w, h) = BoardFinder.shrink(pixels, width: width, height: height, stride: stride)
        var hint = guide.see(BoardFinder.find(small, width: w, height: h), width: Double(w), height: Double(h), at: time)
        // Not while the lens is still focusing; the board stays, so the next look asks again.
        if hint == .shoot, device?.isAdjustingFocus == true { hint = .hold }
        let corners = guide.corners
        Task { @MainActor [hint] in
            guard !capturing else { return }
            pictureSize = CGSize(width: width, height: height)
            self.corners = corners
            self.hint = hint
        }
    }

    #if DEBUG
    /// --preview-camera=<path>: a picture in place of the live one (simulator).
    private(set) var still: UIImage?
    static var stillPath: String? {
        let key = "--preview-camera="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
    }

    private func playStill(_ path: String) async {
        guard let image = UIImage(contentsOfFile: path)?.cgImage else { state = .missing; return }
        let w = image.width, h = image.height
        var grey = [UInt8](repeating: 0, count: w * h)
        CGContext(data: &grey, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?
            .draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        still = UIImage(cgImage: image)
        state = .ready
        while !Task.isCancelled, !capturing {
            let pixels = grey
            finderQueue.async { [self] in
                pixels.withUnsafeBufferPointer { look($0.baseAddress!, w, h, stride: w, at: Date.now.timeIntervalSinceReferenceDate) }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    #endif

    // MARK: - Taking the photo

    func capture(_ done: @escaping (UIImage) -> Void) {
        guard state == .ready, !capturing else { return }
        capturing = true
        #if DEBUG
        if let still { return done(still) }
        #endif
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
