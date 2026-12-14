@preconcurrency import AVFoundation
import CoreImage
import SwiftUI

/// Live picture from a camera the Mac sees as a video device: a Sony body in USB Streaming mode,
/// an HDMI capture card, or the built-in camera. Picture only: camera settings and the trigger are
/// not reachable on this path. A camera connected over Wi-Fi is offered as one more source, with
/// its live view pictures fetched one by one. GAP(cam-liveview).
final class CameraFeed: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Source: Identifiable, Hashable {
        let id: String
        let name: String
    }

    @Published private(set) var sources: [Source] = []
    /// The source that is running, nil while the test scene is shown.
    @Published private(set) var activeID: String?
    @Published var problem: String?

    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "moco.camera-feed")
    private let lock = NSLock()
    private var latest: CIImage?
    private let context = CIContext()
    private var observers: [NSObjectProtocol] = []
    /// Source id of the camera connected over the network.
    static let networkID = "moco.network-live-view"
    private var networkName: String?
    private var networkFetch: (@MainActor () async -> Data?)?
    private var networkTask: Task<Void, Never>?

    override init() {
        super.init()
        refresh()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    var activeName: String? {
        sources.first { $0.id == activeID }?.name
    }

    /// Re-reads the list of video devices; drops the active one if it was unplugged.
    func refresh() {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.external, .builtInWideAngleCamera],
                                                     mediaType: .video, position: .unspecified).devices
        sources = found.map { Source(id: $0.uniqueID, name: $0.localizedName) }
            + (networkName.map { [Source(id: Self.networkID, name: $0)] } ?? [])
        if let activeID, !sources.contains(where: { $0.id == activeID }) {
            select(nil)
            problem = "The camera was disconnected."
        }
    }

    /// Offers a camera connected over the network as a source, or withdraws it with nil.
    /// `fetch` returns one JPEG picture, or nil when the camera has none ready.
    @MainActor
    func setNetworkSource(name: String?, fetch: (@MainActor () async -> Data?)?) {
        networkName = name
        networkFetch = fetch
        if name == nil, activeID == Self.networkID { select(nil) }
        refresh()
    }

    @MainActor
    private func startNetwork() {
        queue.async { [session] in session.stopRunning() }
        setLatest(nil)
        activeID = Self.networkID
        networkTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, let fetch = self.networkFetch {
                if let data = await fetch(), !Task.isCancelled, let image = CIImage(data: data) {
                    self.setLatest(image)
                }
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    /// Starts the given source, or stops the feed with nil.
    func select(_ id: String?) {
        networkTask?.cancel()
        networkTask = nil
        if id == Self.networkID {
            Task { @MainActor in startNetwork() }
            return
        }
        guard let id else {
            activeID = nil
            queue.async { [session] in session.stopRunning() }
            setLatest(nil)
            return
        }
        Task { @MainActor in
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                problem = "Moco may not use the camera. Allow it in System Settings > Privacy & Security > Camera."
                return
            }
            guard let device = AVCaptureDevice(uniqueID: id) else {
                problem = "That camera is no longer connected."
                refresh()
                return
            }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                setLatest(nil)
                activeID = id
                queue.async { [self] in start(input) }
            } catch {
                problem = "Couldn't open \(device.localizedName): \(error.localizedDescription)"
            }
        }
    }

    private func start(_ input: AVCaptureDeviceInput) {
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        session.sessionPreset = .high
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        session.startRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        setLatest(CIImage(cvPixelBuffer: buffer))
    }

    private func setLatest(_ image: CIImage?) {
        lock.lock()
        latest = image
        lock.unlock()
    }

    /// The newest frame at the camera's own resolution, nil until the first one arrives.
    func currentImage() -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    /// Writes the newest frame, without peaking, as a PNG into Pictures/Moco and returns where it went.
    func saveFrame() throws -> URL {
        guard let image = currentImage() else { throw FeedError("no picture from the camera yet") }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let folder = pictures.appendingPathComponent("Moco", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let url = folder.appendingPathComponent("frame-\(stamp.string(from: Date())).png")
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw FeedError("no colour space") }
        try context.writePNGRepresentation(of: image, to: url, format: .RGBA8, colorSpace: space)
        return url
    }
}

struct FeedError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
