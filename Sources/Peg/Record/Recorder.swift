import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import VideoToolbox

enum RecordFormat: String, CaseIterable {
    case gif
    case mp4

    var title: String {
        switch self {
        case .gif: return "GIF 动图"
        case .mp4: return "MP4 视频"
        }
    }

    var shortBadge: String {
        switch self {
        case .gif: return "GIF"
        case .mp4: return "MP4"
        }
    }
}

/// Receives live SCStream sample buffers on a background queue, either writing
/// hardware H.264 frames directly to an AVAssetWriter (MP4) or buffering
/// timestamped CGImages with duplicate-frame compression (GIF).
private final class RecordStreamOutput: NSObject, SCStreamOutput {
    struct GIFFrame {
        let image: CGImage
        let timestamp: Double
    }

    let queue = DispatchQueue(label: "com.zhangshuohua.peg.record-stream", qos: .userInitiated)
    private let format: RecordFormat
    private let maxFrames: Int
    private let maxBytes: Int
    private let maxDuration: Double
    private let onLimitReached: () -> Void

    private var stopped = false
    private var startPTS: Double?

    // GIF buffer
    private var gifFrames: [GIFFrame] = []
    private var gifBytes = 0

    // MP4 writer
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var mp4URL: URL?
    private var sessionStarted = false
    private var videoFrameCount = 0

    init(format: RecordFormat,
         width: Int,
         height: Int,
         maxFrames: Int,
         maxBytes: Int,
         maxDuration: Double,
         onLimitReached: @escaping () -> Void) throws {
        self.format = format
        self.maxFrames = maxFrames
        self.maxBytes = maxBytes
        self.maxDuration = maxDuration
        self.onLimitReached = onLimitReached
        super.init()

        if format == .mp4 {
            let url = Storage.uniqueURL(extension: "mp4")
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let evenW = max(2, (width / 2) * 2)
            let evenH = max(2, (height / 2) * 2)
            let bitrate = max(1_500_000, min(12_000_000, evenW * evenH * 6))
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: evenW,
                AVVideoHeightKey: evenH,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitrate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else {
                throw NSError(domain: "Peg.Recorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法配置 MP4 编码器"])
            }
            writer.add(input)
            guard writer.startWriting() else {
                throw writer.error ?? NSError(domain: "Peg.Recorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法启动 MP4 写入"])
            }
            self.writer = writer
            self.videoInput = input
            self.mp4URL = url
        }
    }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, !stopped, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: raw),
              status == .complete
        else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let seconds = pts.isValid ? CMTimeGetSeconds(pts) : CACurrentMediaTime()
        if startPTS == nil { startPTS = seconds }
        if let base = startPTS, seconds - base >= maxDuration {
            stopped = true
            DispatchQueue.main.async(execute: onLimitReached)
            return
        }

        switch format {
        case .gif:
            guard gifFrames.count < maxFrames, gifBytes < maxBytes else {
                stopped = true
                DispatchQueue.main.async(execute: onLimitReached)
                return
            }
            guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            var cg: CGImage?
            VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &cg)
            guard let cg, cg.width > 0, cg.height > 0 else { return }
            gifFrames.append(GIFFrame(image: cg, timestamp: seconds))
            gifBytes += cg.height * (cg.bytesPerRow > 0 ? cg.bytesPerRow : cg.width * 4)

        case .mp4:
            guard let writer, let input = videoInput, writer.status == .writing else { return }
            if !sessionStarted {
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
            }
            if input.isReadyForMoreMediaData {
                if input.append(sampleBuffer) {
                    videoFrameCount += 1
                }
            }
        }
    }

    func finish(discard: Bool, completion: @escaping (URL?) -> Void) {
        queue.async { [weak self] in
            guard let self else { completion(nil); return }
            self.stopped = true

            if discard {
                self.gifFrames.removeAll()
                self.gifBytes = 0
                if let writer = self.writer {
                    writer.cancelWriting()
                }
                if let url = self.mp4URL {
                    try? FileManager.default.removeItem(at: url)
                }
                completion(nil)
                return
            }

            switch self.format {
            case .gif:
                let captured = self.gifFrames
                self.gifFrames.removeAll()
                self.gifBytes = 0
                guard captured.count >= 2 else {
                    completion(nil)
                    return
                }
                completion(Self.writeGIF(captured))

            case .mp4:
                guard let writer = self.writer, let input = self.videoInput,
                      let url = self.mp4URL, self.sessionStarted, self.videoFrameCount >= 2 else {
                    self.writer?.cancelWriting()
                    if let url = self.mp4URL { try? FileManager.default.removeItem(at: url) }
                    completion(nil)
                    return
                }
                input.markAsFinished()
                writer.finishWriting {
                    completion(writer.status == .completed ? url : nil)
                }
            }
        }
    }

    /// Writes an animated GIF using actual inter-frame timestamps (preventing
    /// fast-forward drift on dropped frames) and merges consecutive identical
    /// frames by extending the previous frame's duration.
    private static func writeGIF(_ rawFrames: [GIFFrame]) -> URL? {
        // Compute real per-frame durations and coalesce duplicate static frames.
        struct Merged {
            let image: CGImage
            var delay: Double
        }

        var merged: [Merged] = []
        merged.reserveCapacity(rawFrames.count)

        for i in 0..<rawFrames.count {
            let dt: Double
            if i + 1 < rawFrames.count {
                let raw = rawFrames[i + 1].timestamp - rawFrames[i].timestamp
                dt = max(0.03, min(1.5, raw))
            } else {
                dt = merged.last?.delay ?? (1.0 / 12.0)
            }
            let current = rawFrames[i].image
            if !merged.isEmpty, imagesLookIdentical(merged[merged.count - 1].image, current) {
                merged[merged.count - 1].delay = min(3.0, merged[merged.count - 1].delay + dt)
            } else {
                merged.append(Merged(image: current, delay: dt))
            }
        }

        guard !merged.isEmpty else { return nil }
        let url = Storage.uniqueURL(extension: "gif")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL,
                                                               UTType.gif.identifier as CFString,
                                                               merged.count, nil) else { return nil }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)

        for entry in merged {
            let roundedDelay = (entry.delay * 100).rounded() / 100
            let props: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFUnclampedDelayTime: roundedDelay,
                    kCGImagePropertyGIFDelayTime: roundedDelay
                ]
            ]
            CGImageDestinationAddImage(destination, entry.image, props as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else { return nil }
        return url
    }

    /// Fast strided pixel equality check to merge consecutive unchanged frames.
    private static func imagesLookIdentical(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height,
              a.bytesPerRow == b.bytesPerRow,
              let da = a.dataProvider?.data as Data?,
              let db = b.dataProvider?.data as Data?,
              da.count == db.count, da.count > 0
        else { return false }

        let count = da.count
        let step = max(4, count / 512)
        return da.withUnsafeBytes { ra in
            db.withUnsafeBytes { rb in
                guard let pa = ra.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let pb = rb.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return false }
                var offset = 0
                while offset < count {
                    if abs(Int(pa[offset]) - Int(pb[offset])) > 2 { return false }
                    offset += step
                }
                return true
            }
        }
    }
}

/// Records a screen region as an animated GIF or hardware-encoded MP4 using a
/// single continuous SCStream.
@MainActor
final class Recorder {
    static let shared = Recorder()

    private(set) var isRecording = false
    private var stream: SCStream?
    private var output: RecordStreamOutput?
    private var started = Date()
    private var hud: RecordHUD?
    private var border: RecordBorder?
    private var activeFormat: RecordFormat = .gif

    private let maxGIFFrames = 240              // ~20s at 12fps
    private let maxGIFBytes = 320 * 1024 * 1024
    private let maxGIFWidth: CGFloat = 900

    var elapsed: TimeInterval { Date().timeIntervalSince(started) }

    func begin(region: CGRect, on screen: NSScreen) async {
        guard !isRecording else { return }
        let format = Prefs.recordFormat
        activeFormat = format
        started = Date()

        let hud = RecordHUD(format: format)
        hud.onStop = { Recorder.shared.stop() }
        hud.onCancel = { Recorder.shared.cancel() }
        hud.show(near: region, on: screen)
        self.hud = hud

        let border = RecordBorder(region: region, on: screen)
        border.show()
        self.border = border

        let hidden = [hud.windowNumber, border.windowNumber].map { CGWindowID($0) }
        guard let prepared = await prepareStream(region: region, on: screen, format: format, hiding: hidden) else {
            DebugLog.log("record: could not prepare SCStream")
            hud.close()
            border.close()
            self.hud = nil
            self.border = nil
            HUDToast.shared.show("无法启动录屏")
            return
        }

        do {
            try await prepared.stream.startCapture()
        } catch {
            DebugLog.log("record: startCapture failed \(error)")
            hud.close()
            border.close()
            self.hud = nil
            self.border = nil
            HUDToast.shared.show("录屏启动失败")
            return
        }

        self.stream = prepared.stream
        self.output = prepared.output
        self.isRecording = true
        NSSound(named: "Tink")?.play()
    }

    private func prepareStream(region: CGRect,
                               on screen: NSScreen,
                               format: RecordFormat,
                               hiding windowIDs: [CGWindowID]) async -> (stream: SCStream, output: RecordStreamOutput)? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let id = Displays.id(of: screen),
              let display = content.displays.first(where: { $0.displayID == id })
        else { return nil }

        let excluded = content.windows.filter { windowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)

        let mode = CGDisplayCopyDisplayMode(display.displayID)
        let scale = CGFloat(mode?.pixelWidth ?? display.width) / max(1, screen.frame.width)
        var pixW = max(2, Int((region.width * scale).rounded()))
        var pixH = max(2, Int((region.height * scale).rounded()))

        if format == .gif, CGFloat(pixW) > maxGIFWidth {
            let factor = maxGIFWidth / CGFloat(pixW)
            pixW = max(2, Int((CGFloat(pixW) * factor).rounded()))
            pixH = max(2, Int((CGFloat(pixH) * factor).rounded()))
        } else if format == .mp4 {
            // H.264 requires even dimensions.
            pixW = max(2, (pixW / 2) * 2)
            pixH = max(2, (pixH / 2) * 2)
        }

        let config = SCStreamConfiguration()
        config.sourceRect = region
        config.width = pixW
        config.height = pixH
        config.showsCursor = true
        config.scalesToFit = true
        config.captureResolution = .best
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = format == .gif
            ? CMTime(value: 1, timescale: 12)
            : CMTime(value: 1, timescale: 30)
        config.queueDepth = 5

        guard let output = try? RecordStreamOutput(
            format: format,
            width: pixW,
            height: pixH,
            maxFrames: maxGIFFrames,
            maxBytes: maxGIFBytes,
            maxDuration: format == .gif ? 20 : 60,
            onLimitReached: {
                MainActor.assumeIsolated { Recorder.shared.stop() }
            }
        ) else { return nil }

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        } catch {
            return nil
        }
        return (stream, output)
    }

    func cancel() {
        guard isRecording else { return }
        finishRecording(discard: true)
    }

    func stop() {
        guard isRecording else { return }
        finishRecording(discard: false)
    }

    private func finishRecording(discard: Bool) {
        isRecording = false
        let activeStream = stream
        let activeOutput = output
        let activeHUD = hud
        stream = nil
        output = nil
        border?.close()
        border = nil

        if discard {
            hud?.close()
            hud = nil
            activeStream?.stopCapture { _ in }
            activeOutput?.finish(discard: true) { _ in }
            HUDToast.shared.show("已取消录制")
            return
        }

        NSSound(named: "Pop")?.play()
        activeHUD?.setEncoding(format: activeFormat)

        let format = activeFormat
        activeStream?.stopCapture { _ in
            activeOutput?.finish(discard: false) { url in
                let thumb = url.flatMap { Thumbnailer.make($0, maxPixel: 560) }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        activeHUD?.close()
                        if self.hud === activeHUD { self.hud = nil }
                        guard let url else {
                            HUDToast.shared.show("录制时间太短，未保存")
                            return
                        }
                        Clip.copy(contentsOf: url)
                        Shelf.shared.insert(url, thumb: thumb)
                        Shelf.shared.flash()
                        HUDToast.shared.show("已保存并复制 \(format.shortBadge)")
                    }
                }
            }
        }
    }
}

/// The recording pill: red dot, format badge, elapsed clock, Stop & Cancel buttons.
final class RecordHUD: NSPanel {
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private let stopButton = NSButton(title: "停止", target: nil, action: nil)
    private let cancelButton = NSButton(title: "取消", target: nil, action: nil)
    private let formatBadge: String
    private var clock: Timer?

    init(format: RecordFormat) {
        self.formatBadge = format.shortBadge
        super.init(contentRect: NSRect(x: 0, y: 0, width: 204, height: 32),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false

        let view = NSView(frame: NSRect(x: 0, y: 0, width: 204, height: 32))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(calibratedWhite: 0.1, alpha: 0.90).cgColor
        view.layer?.cornerRadius = 16

        label.frame = NSRect(x: 12, y: 8, width: 102, height: 16)
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.stringValue = "● \(formatBadge)  0:00"
        view.addSubview(label)

        stopButton.frame = NSRect(x: 116, y: 5, width: 40, height: 22)
        stopButton.bezelStyle = .inline
        stopButton.isBordered = false
        stopButton.font = .systemFont(ofSize: 12, weight: .semibold)
        stopButton.contentTintColor = NSColor(calibratedRed: 1, green: 0.42, blue: 0.42, alpha: 1)
        stopButton.target = self
        stopButton.action = #selector(hitStop)
        view.addSubview(stopButton)

        cancelButton.frame = NSRect(x: 158, y: 5, width: 38, height: 22)
        cancelButton.bezelStyle = .inline
        cancelButton.isBordered = false
        cancelButton.font = .systemFont(ofSize: 11.5, weight: .regular)
        cancelButton.contentTintColor = NSColor.white.withAlphaComponent(0.65)
        cancelButton.target = self
        cancelButton.action = #selector(hitCancel)
        view.addSubview(cancelButton)

        contentView = view
    }

    func show(near region: CGRect, on screen: NSScreen) {
        let size = frame.size
        let top = screen.frame.maxY - region.minY
        let bottom = screen.frame.maxY - region.maxY
        var origin = CGPoint(x: screen.frame.minX + region.midX - size.width / 2,
                             y: top + 10)
        if origin.y + size.height > screen.frame.maxY - 8 {
            origin.y = bottom - size.height - 10
        }
        origin.x = min(max(screen.frame.minX + 8, origin.x), screen.frame.maxX - size.width - 8)
        origin.y = min(max(screen.frame.minY + 8, origin.y), screen.frame.maxY - size.height - 8)
        setFrameOrigin(origin)
        orderFrontRegardless()

        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Recorder.shared.isRecording else { return }
                self.tick(elapsed: Recorder.shared.elapsed)
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    func tick(elapsed: TimeInterval) {
        let seconds = Int(elapsed)
        label.stringValue = String(format: "● %@  %d:%02d", formatBadge, seconds / 60, seconds % 60)
    }

    func setEncoding(format: RecordFormat) {
        clock?.invalidate()
        clock = nil
        label.frame = NSRect(x: 14, y: 8, width: 176, height: 16)
        label.alignment = .center
        label.stringValue = "正在生成 \(format.shortBadge)…"
        stopButton.isHidden = true
        cancelButton.isHidden = true
    }

    @objc private func hitStop() { onStop?() }
    @objc private func hitCancel() { onCancel?() }

    override func close() {
        clock?.invalidate()
        clock = nil
        super.close()
    }
}

final class RecordBorder: NSPanel {
    init(region: CGRect, on screen: NSScreen) {
        let appKit = CGRect(x: screen.frame.minX + region.minX,
                            y: screen.frame.maxY - region.maxY,
                            width: region.width,
                            height: region.height)
        super.init(contentRect: appKit.insetBy(dx: -10, dy: -10),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        contentView = RecordBorderView(frame: NSRect(origin: .zero, size: frame.size))
    }

    func show() { orderFrontRegardless() }
}

private final class RecordBorderView: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        FrameStyle.draw(in: bounds.insetBy(dx: 10, dy: 10))
    }
}
