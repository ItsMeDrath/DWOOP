#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation
import CoreImage
import Photos
import StrandDesign
import WhoopProtocol

// MARK: - Live camera
//
// The camera of a running session: heart rate, its trace, activity strain and calories over the picture. The same overlay view is drawn on
// screen and rendered into every saved frame, so a photo or video shows exactly what was framed.

/// The overlay's own canvas, 9:16. Rendered at `scale` it is the 1080 x 1920 of a saved frame.
private enum LiveCameraCanvas {
    static let size = CGSize(width: 360, height: 640)
    static let scale: CGFloat = 3
}

/// The dark ring behind the dial: it swells out of the disc and fades, once per heartbeat. The preview and the saved frames read the same clock.
final class NunaLiveCameraBeat {
    struct Ring { let radius: CGFloat; let opacity: Double }

    /// The dial's centre on the overlay canvas, and the disc the ring grows from.
    static let centre = CGPoint(x: 180, y: 482)
    private static let discRadius: CGFloat = 59
    private static let growth: CGFloat = 48

    private let lock = NSLock()
    private var bpm: Int?
    private var phase = 0.0
    private var at = CACurrentMediaTime()

    /// A new rate carries on from where the current beat is, so the ring never jumps.
    func set(bpm new: Int?) {
        lock.lock(); defer { lock.unlock() }
        advance()
        bpm = new
    }

    /// nil when there is no heart rate to beat to.
    func ring() -> Ring? {
        lock.lock(); defer { lock.unlock() }
        advance()
        guard let bpm, bpm > 0 else { return nil }
        let eased = 1 - (1 - phase) * (1 - phase)
        return Ring(radius: Self.discRadius + Self.growth * CGFloat(eased), opacity: 0.55 * (1 - phase))
    }

    private func advance() {
        let now = CACurrentMediaTime()
        if let bpm { phase = (phase + (now - at) * Double(bpm) / 60).truncatingRemainder(dividingBy: 1) }
        at = now
    }
}

/// What the overlay shows at one moment.
struct NunaLiveCameraReading: Equatable {
    var bpm: Int?
    var hideBpm = false
    var strain: Double = 0
    var calories: Int?
    var trace: [Int] = []
}

private struct NunaLiveCameraOverlay: View {
    let reading: NunaLiveCameraReading

    var body: some View {
        ZStack {
            VStack(spacing: 8) {
                WhoopWordmark()
                    .frame(width: 78, height: 14)
                    .padding(.bottom, 2)
                tile(label: "Activity strain") {
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 4)
                        Circle().trim(from: 0, to: min(max(reading.strain / 100, 0), 1))
                            .stroke(NunaScoreStyle.effortRing, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        number(String(format: "%.1f", locale: AppLanguage.activeLocale, reading.strain * UnitFormatter.effortScaleFactor), size: 20)
                    }
                    .frame(width: 58, height: 58)
                }
                tile(label: "Calories") {
                    VStack(spacing: 6) {
                        Image(systemName: "flame.fill").font(.system(size: 22)).foregroundStyle(.white)
                        number(reading.calories.map(String.init) ?? "–", size: 22)
                    }
                    .frame(height: 58)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            trace
                .frame(height: 56)
                .padding(.bottom, 26)
                .frame(maxHeight: .infinity, alignment: .bottom)

            ZStack {
                // Holds the dial's place; the beating ring is drawn underneath (see `NunaLiveCameraBeat`).
                Color.clear.frame(width: 184, height: 184)
                Circle().fill(.black.opacity(0.82)).frame(width: 118, height: 118)
                VStack(spacing: 0) {
                    Image(systemName: "heart.fill").font(.system(size: 15)).foregroundStyle(.white)
                    number(reading.hideBpm ? "•••" : (reading.bpm.map(String.init) ?? "–"), size: 46)
                    cap("bpm")
                }
            }
            .padding(.bottom, 66)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(width: LiveCameraCanvas.size.width, height: LiveCameraCanvas.size.height)
    }

    private func number(_ text: String, size: CGFloat) -> some View {
        Text(verbatim: text).font(.nuna(size: size, weight: .bold, design: NunaType.design)).monospacedDigit()
            .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
    }

    private func cap(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.nuna(size: 9, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
            .foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
    }

    private func tile<Content: View>(label: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 8) { content(); cap(label) }
            .frame(width: 88, height: 108)
            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// The last few minutes of heart rate, scaled to its own range. Hidden together with the number.
    private var trace: some View {
        Canvas { context, size in
            let values = reading.hideBpm ? [] : reading.trace
            guard values.count > 1, let low = values.min(), let high = values.max() else { return }
            let span = CGFloat(max(high - low, 10))
            var path = Path()
            for (i, v) in values.enumerated() {
                let point = CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1),
                                    y: size.height - 2 - (size.height - 4) * CGFloat(v - low) / span)
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        }
    }
}

// MARK: - Capture

/// Camera and microphone in, composited frames out. Everything that touches the session or the writer runs on `queue`.
final class NunaLiveCameraEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    enum Status { case starting, ready, denied, unavailable }

    @Published private(set) var status = Status.starting
    @Published private(set) var recordingSince: Date?
    @Published var message: String?

    let session = AVCaptureSession()
    let beat = NunaLiveCameraBeat()
    private let queue = DispatchQueue(label: "nuna.live.camera")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let context = CIContext()
    private var position = AVCaptureDevice.Position.back
    private var overlay: CIImage?
    private var wantsPhoto = false
    private var recording = false
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?

    func start() {
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                await MainActor.run { status = .denied }
                return
            }
            // A refused microphone still records, without sound.
            let audio = await AVCaptureDevice.requestAccess(for: .audio)
            queue.async { self.configure(audio: audio) }
        }
    }

    private func configure(audio: Bool) {
        let audioSession = AVAudioSession.sharedInstance()
        if audio {
            // Mix with others, so music playing during the session carries on.
            try? audioSession.setCategory(.playAndRecord, mode: .videoRecording, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
            try? audioSession.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try? audioSession.setActive(true)
        }
        session.automaticallyConfiguresApplicationAudioSession = false
        session.beginConfiguration()
        session.sessionPreset = .hd1920x1080
        guard addCamera(position) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.status = .unavailable }
            return
        }
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
        if audio, let mic = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: mic), session.canAddInput(input) {
            session.addInput(input)
            audioOutput.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        }
        orient()
        session.commitConfiguration()
        session.startRunning()
        DispatchQueue.main.async { self.status = .ready }
    }

    private func addCamera(_ position: AVCaptureDevice.Position) -> Bool {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return false }
        session.addInput(input)
        return true
    }

    /// Upright portrait frames, mirrored for the front camera the way the preview shows it.
    private func orient() {
        guard let connection = videoOutput.connection(with: .video) else { return }
        if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = position == .front
        }
    }

    func flip() {
        queue.async {
            guard !self.recording else { return }
            let old = self.position
            self.position = old == .back ? .front : .back
            self.session.beginConfiguration()
            for case let input as AVCaptureDeviceInput in self.session.inputs where input.device.hasMediaType(.video) {
                self.session.removeInput(input)
            }
            if !self.addCamera(self.position) {
                self.position = old
                _ = self.addCamera(old)
            }
            self.orient()
            self.session.commitConfiguration()
        }
    }

    func setOverlay(_ image: CGImage) {
        let ci = CIImage(cgImage: image)
        queue.async { self.overlay = ci }
    }

    func takePhoto() { queue.async { self.wantsPhoto = true } }

    @MainActor func startRecording() {
        recordingSince = Date()
        queue.async { self.recording = true }
    }

    @MainActor func stopRecording() {
        guard recordingSince != nil else { return }
        recordingSince = nil
        let task = UIApplication.shared.beginBackgroundTask()
        queue.async {
            self.finishWriting { DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) } }
        }
    }

    /// Finishes any recording first, then releases the camera and hands audio back.
    @MainActor func stop() {
        stopRecording()
        queue.async {
            self.session.stopRunning()
            try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if output === audioOutput {
            if writer?.status == .writing, audioInput?.isReadyForMoreMediaData == true { audioInput?.append(sampleBuffer) }
            return
        }
        guard wantsPhoto || recording, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var frame = CIImage(cvPixelBuffer: pixels)
        if let ring = beat.ring() { frame = draw(ring, over: frame) }
        if let overlay {
            let fit = CGAffineTransform(scaleX: frame.extent.width / overlay.extent.width, y: frame.extent.height / overlay.extent.height)
            frame = overlay.transformed(by: fit).composited(over: frame)
        }
        if wantsPhoto {
            wantsPhoto = false
            if let cg = context.createCGImage(frame, from: frame.extent), let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.92) {
                save(message: String(localized: "Photo saved")) { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil) }
            }
        }
        guard recording else { return }
        if writer == nil { beginWriting(size: frame.extent.size, at: time) }
        guard writer?.status == .writing, videoInput?.isReadyForMoreMediaData == true, let pool = adaptor?.pixelBufferPool else { return }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return }
        context.render(frame, to: out)
        adaptor?.append(out, withPresentationTime: time)
    }

    private func draw(_ ring: NunaLiveCameraBeat.Ring, over frame: CIImage) -> CIImage {
        let scale = frame.extent.width / LiveCameraCanvas.size.width
        // Core Image counts from the bottom left.
        let centre = CIVector(x: NunaLiveCameraBeat.centre.x * scale,
                              y: (LiveCameraCanvas.size.height - NunaLiveCameraBeat.centre.y) * scale)
        guard let circle = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": centre,
            "inputRadius0": ring.radius * scale - 1.5,
            "inputRadius1": ring.radius * scale,
            "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: ring.opacity),
            "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        ])?.outputImage else { return frame }
        return circle.composited(over: frame).cropped(to: frame.extent)
    }

    private func beginWriting(size: CGSize, at time: CMTime) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).mov")
        guard let new = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)
        ])
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)
        ])
        new.add(video)
        if session.outputs.contains(audioOutput),
           let settings = audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            audio.expectsMediaDataInRealTime = true
            if new.canAdd(audio) { new.add(audio); audioInput = audio }
        }
        videoInput = video
        writer = new
        if new.startWriting() { new.startSession(atSourceTime: time) }
    }

    private func finishWriting(done: @escaping () -> Void) {
        recording = false
        guard let finished = writer else { done(); return }
        let video = videoInput, audio = audioInput
        writer = nil; videoInput = nil; audioInput = nil; adaptor = nil
        guard finished.status == .writing else {
            report(String(localized: "The video could not be recorded."))
            done()
            return
        }
        video?.markAsFinished()
        audio?.markAsFinished()
        finished.finishWriting {
            let url = finished.outputURL
            guard finished.status == .completed else {
                self.report(String(localized: "The video could not be recorded."))
                done()
                return
            }
            self.save(message: String(localized: "Video saved"), done: { try? FileManager.default.removeItem(at: url); done() }) {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
        }
    }

    private func save(message: String, done: @escaping () -> Void = {}, change: @escaping () -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.report(String(localized: "Allow adding to Photos in iOS Settings to save."))
                done()
                return
            }
            PHPhotoLibrary.shared().performChanges(change) { ok, _ in
                self.report(ok ? message : String(localized: "Could not save to Photos."))
                done()
            }
        }
    }

    private func report(_ text: String) {
        DispatchQueue.main.async { self.message = text }
    }
}

private struct NunaCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class View: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }

    func makeUIView(context: Context) -> View {
        let view = View()
        if let layer = view.layer as? AVCaptureVideoPreviewLayer {
            layer.session = session
            layer.videoGravity = .resizeAspectFill
        }
        return view
    }

    func updateUIView(_ uiView: View, context: Context) {}
}

// MARK: - Screen

struct NunaLiveCameraView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @StateObject private var camera = NunaLiveCameraEngine()
    @State private var reading = NunaLiveCameraReading()
    @State private var videoMode = false
    @State private var idleWasDisabled = false
    let hideBpm: Bool
    /// A gym session is read from its own meter; it is not `AppModel.activeWorkout`.
    var gym = false

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                topBar
                GeometryReader { geo in
                    let width = min(geo.size.width, geo.size.height * 9 / 16)
                    ZStack {
                        if camera.status == .ready { NunaCameraPreview(session: camera.session) }
                        beatingRing.scaleEffect(width / LiveCameraCanvas.size.width)
                        NunaLiveCameraOverlay(reading: reading).scaleEffect(width / LiveCameraCanvas.size.width)
                        if camera.status == .denied || camera.status == .unavailable { unavailableNote }
                    }
                    .frame(width: width, height: width * 16 / 9)
                    .clipped()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                controls
            }
            .padding(.vertical, 8)
        }
        .onAppear {
            idleWasDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            refresh()
            render()
            camera.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = idleWasDisabled
            camera.stop()
        }
        .onReceive(tick) { _ in refresh() }
        .onChange(of: model.bpm) { _, _ in refresh() }
        .onChange(of: reading) { _, _ in render() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { camera.stopRecording() } }
        .task(id: camera.message) {
            guard camera.message != nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { camera.message = nil }
        }
    }

    private var beatingRing: some View {
        TimelineView(.animation) { _ in
            let ring = camera.beat.ring()
            Circle().fill(.black.opacity(ring?.opacity ?? 0))
                .frame(width: (ring?.radius ?? 0) * 2, height: (ring?.radius ?? 0) * 2)
                .position(NunaLiveCameraBeat.centre)
        }
        .frame(width: LiveCameraCanvas.size.width, height: LiveCameraCanvas.size.height)
        .allowsHitTesting(false)
    }

    /// Reads the running session. After it ends the last reading stays on screen.
    private func refresh() {
        guard let w = gym ? NunaLiftLiveMeter.shared.workout : model.activeWorkout else { return }
        reading = NunaLiveCameraReading(bpm: model.bpm, hideBpm: hideBpm, strain: w.liveStrain,
                                        calories: NunaLiveMetrics.kcal(w, model: model),
                                        trace: w.samples.suffix(180).map { Int($0.bpm) })
        camera.beat.set(bpm: hideBpm ? nil : model.bpm)
    }

    @MainActor private func render() {
        let renderer = ImageRenderer(content: NunaLiveCameraOverlay(reading: reading).environment(\.colorScheme, .dark))
        renderer.scale = LiveCameraCanvas.scale
        renderer.isOpaque = false
        if let image = renderer.cgImage { camera.setOverlay(image) }
    }

    private var topBar: some View {
        HStack {
            round("xmark", label: "Close") { dismiss() }
            Spacer()
            if let since = camera.recordingSince {
                Text(since, style: .timer).font(.nuna(size: 16, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 6).background(NunaPalette.alert, in: Capsule())
            } else if let message = camera.message {
                Text(verbatim: message).font(.nuna(size: 13, weight: .semibold)).foregroundStyle(.white).textCase(nil).multilineTextAlignment(.center)
            }
            Spacer()
            round("arrow.triangle.2.circlepath.camera", label: "Switch camera") { camera.flip() }
                .opacity(camera.recordingSince == nil ? 1 : 0.3).disabled(camera.recordingSince != nil)
        }
        .padding(.horizontal, NunaSpacing.screenH)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 28) {
                mode("Photo", video: false)
                mode("Video", video: true)
            }
            .disabled(camera.recordingSince != nil)
            Button {
                if !videoMode { camera.takePhoto() }
                else if camera.recordingSince == nil { camera.startRecording() }
                else { camera.stopRecording() }
            } label: {
                ZStack {
                    Circle().strokeBorder(.white, lineWidth: 4).frame(width: 72, height: 72)
                    if camera.recordingSince != nil {
                        RoundedRectangle(cornerRadius: 6).fill(NunaPalette.alert).frame(width: 30, height: 30)
                        WhoopMonogram().fill(.white).frame(width: 19, height: 14)
                    } else {
                        Circle().fill(videoMode ? NunaPalette.alert : .white).frame(width: 58, height: 58)
                        WhoopMonogram().fill(videoMode ? .white : .black).frame(width: 25, height: 19)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(camera.status != .ready)
            .opacity(camera.status == .ready ? 1 : 0.4)
            .accessibilityLabel(Text(!videoMode ? "Take photo" : (camera.recordingSince == nil ? "Start recording" : "Stop recording")))
        }
    }

    private func mode(_ title: LocalizedStringKey, video: Bool) -> some View {
        Button { videoMode = video } label: {
            Text(title).font(.nuna(size: 13, weight: .heavy)).tracking(nunaTrackingLabel).textCase(.uppercase)
                .foregroundStyle(videoMode == video ? .white : .white.opacity(0.45))
        }.buttonStyle(.plain)
    }

    private func round(_ icon: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    private var unavailableNote: some View {
        VStack(spacing: 12) {
            Text(camera.status == .denied ? "Camera access is off." : "The camera is not available.")
                .font(.nuna(size: 15, weight: .semibold)).foregroundStyle(.white)
            if camera.status == .denied {
                Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            }
        }
        .padding(16).background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// The LIVE button on the activity screen: a camera inside a broken ring.
struct NunaLiveCameraButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                // The artwork carries its own broken ring; this size puts it at 32.8 pt across, centred in the button.
                Image("LiveCameraIcon").resizable()
                    .frame(width: 51.2, height: 74.2)
                    .offset(x: -1.1, y: 6.4)
            }
            .frame(width: 40, height: 40)
            .foregroundStyle(NunaPalette.textPrimary)
            .frame(minWidth: NoopButtonMetrics.minHitTarget)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Live camera"))
    }
}
#endif
