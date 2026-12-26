import AppKit
import ScreenCaptureKit

struct CaptureResult {
    var windows: [CGWindowID: (window: SCWindow, image: CGImage)] = [:]
    var backdrop: CGImage?
}

enum Capture {
    private static func configuration(size: CGSize, scale: CGFloat) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = max(1, Int(size.width * scale))
        config.height = max(1, Int(size.height * scale))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.backgroundColor = .clear
        return config
    }

    /// Stills of each window, plus the display with those windows removed.
    static func stills(of ids: [CGWindowID], display: CGDirectDisplayID, scale: CGFloat) async throws -> CaptureResult {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let wanted = Set(ids)
        let windows = content.windows.filter { wanted.contains($0.windowID) }
        var result = CaptureResult()

        async let backdrop: CGImage? = {
            guard let target = content.displays.first(where: { $0.displayID == display }) else { return nil }
            let filter = SCContentFilter(display: target, excludingWindows: windows)
            let config = configuration(size: CGSize(width: target.width, height: target.height), scale: scale)
            return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }()

        await withTaskGroup(of: (SCWindow, CGImage?).self) { group in
            for window in windows {
                group.addTask {
                    let filter = SCContentFilter(desktopIndependentWindow: window)
                    let config = configuration(size: window.frame.size, scale: scale)
                    return (window, try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config))
                }
            }
            for await (window, image) in group {
                if let image { result.windows[window.windowID] = (window, image) }
            }
        }
        result.backdrop = await backdrop
        return result
    }

    fileprivate static func streamConfiguration(for window: SCWindow, scale: CGFloat) -> SCStreamConfiguration {
        let config = configuration(size: window.frame.size, scale: scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.queueDepth = 5
        return config
    }
}

/// Keeps one window's preview live by handing its frames to a layer.
final class LiveWindow: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let layer: CALayer
    /// The layer only holds the surface, so keep the buffers alive or
    /// ScreenCaptureKit would recycle them while still on screen.
    private var recent: [CMSampleBuffer] = []
    private var stopped = false

    init(window: SCWindow, layer: CALayer, scale: CGFloat) {
        self.layer = layer
        super.init()
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window),
                              configuration: Capture.streamConfiguration(for: window, scale: scale), delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
            stream.startCapture { _ in }
            self.stream = stream
        } catch {
            NSLog("FanFlip: live preview unavailable: \(error.localizedDescription)")
        }
    }

    func stop() {
        stopped = true
        stream?.stopCapture { _ in }
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopped, type == .screen,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue,
              let pixels = CMSampleBufferGetImageBuffer(sample),
              let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue() else { return }
        recent = Array((recent + [sample]).suffix(2))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = surface
        CATransaction.commit()
    }
}
