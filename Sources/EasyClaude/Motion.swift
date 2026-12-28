import AppKit
import AVFoundation
import CoreImage
import IOKit.ps

/// Plays a theme's film behind the window: slowly, silently and in a loop.
/// It only runs while someone could be looking and the Mac has power to spare; otherwise it rests on the last frame.
final class Motion {
    static let changed = Notification.Name("movingBackground")
    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: "movingBackground") }
        set {
            UserDefaults.standard.set(newValue, forKey: "movingBackground")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
    static var onBattery: Bool {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPMBatteryPowerKey
    }
    /// More frames than this don't look smoother when everything moves slowly.
    private static let rate = 15.0

    private let url: URL
    private let blur: Double
    private let show: (CVPixelBuffer, CVPixelBuffer?) -> Void
    private let queue = DispatchQueue(label: "motion", qos: .utility, autoreleaseFrequency: .workItem)
    private var timer: DispatchSourceTimer?
    // Used only on the queue.
    private var reader: AVAssetReader?
    private var frames: AVAssetReaderTrackOutput?
    private var clock = 0.0
    private var pool: CVPixelBufferPool?
    private lazy var context = CIContext(options: [.cacheIntermediates: false])

    /// `show` gets each frame, and a small softened copy for behind the session, on the main thread.
    init(_ url: URL, blur: Double, show: @escaping (CVPixelBuffer, CVPixelBuffer?) -> Void) {
        self.url = url
        self.blur = blur
        self.show = show
    }
    deinit { timer?.cancel() }

    var isPlaying: Bool {
        get { timer != nil }
        set {
            guard newValue != isPlaying else { return }
            timer?.cancel()
            timer = nil
            guard newValue else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 1 / Self.rate, leeway: .milliseconds(10))
            t.setEventHandler { [weak self, weak t] in
                guard let self else { return }
                guard let frame = self.next() else { t?.cancel(); return } // not a film we can read: the picture stays
                let soft = self.soften(frame)
                DispatchQueue.main.async { if let t, self.timer === t, !t.isCancelled { self.show(frame, soft) } }
            }
            timer = t
            t.resume()
        }
    }

    private func next() -> CVPixelBuffer? {
        clock += 1 / Self.rate
        for fresh in [false, true] {
            if fresh { guard open() else { return nil } }
            while let s = frames?.copyNextSampleBuffer() {
                guard let image = CMSampleBufferGetImageBuffer(s) else { continue }
                // Skips ahead in films with more frames than are shown.
                if CMSampleBufferGetPresentationTimeStamp(s).seconds + 0.001 >= clock { return image }
            }
        }
        return nil
    }

    /// Starts from the beginning, which also happens after the last frame.
    private func open() -> Bool {
        clock = 0
        frames = nil
        reader = nil
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first, let r = try? AVAssetReader(asset: asset) else { return false }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        out.alwaysCopiesSampleData = false
        guard r.canAdd(out) else { return false }
        r.add(out)
        guard r.startReading() else { return false }
        reader = r
        frames = out
        return true
    }

    private func soften(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        guard blur > 0 else { return frame }
        let w = CVPixelBufferGetWidth(frame) / 4, h = CVPixelBufferGetHeight(frame) / 4
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
            ] as CFDictionary, &pool)
        }
        var out: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess, let out else { return nil }
        let small = CIImage(cvPixelBuffer: frame).transformed(by: .init(scaleX: 0.25, y: 0.25))
        context.render(small.clampedToExtent().applyingGaussianBlur(sigma: blur * 1.5 / 4), to: out,
                       bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return out
    }
}
