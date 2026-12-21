import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

public struct CapturedFrameMeta: Equatable, Sendable {
    public let sequence: UInt32
    public let displayId: Int
    public let width: Int
    public let height: Int
    public let changedRect: [Int] // [x, y, w, h] in frame pixels
    public let changeRatio: Double // true fraction (0.0...1.0) of changed screen tiles
}

/// Fast grid-based visual change estimator on downsampled grayscale tiles.
public final class FrameDiffEstimator {
    private let gridW = 64
    private let gridH = 36
    private var previousLuma: [UInt8]?

    public init() {}

    public func reset() {
        previousLuma = nil
    }

    /// Estimate changed bounding box `[x, y, w, h]` AND true changed tile fraction `0.0...1.0`.
    public func changedMetrics(for cgImage: CGImage, frameWidth: Int, frameHeight: Int) -> (rect: [Int], ratio: Double) {
        guard frameWidth > 0, frameHeight > 0 else { return ([0, 0, 0, 0], 0.0) }
        let sample = Self.downsampleGrayscale(cgImage, width: gridW, height: gridH)
        defer { previousLuma = sample }
        guard let prev = previousLuma, prev.count == sample.count else {
            return ([0, 0, frameWidth, frameHeight], 1.0)
        }
        return Self.computeChangedMetrics(
            previous: prev,
            current: sample,
            gridWidth: gridW,
            gridHeight: gridH,
            frameWidth: frameWidth,
            frameHeight: frameHeight
        )
    }

    public static func computeChangedRect(
        previous: [UInt8],
        current: [UInt8],
        gridWidth: Int,
        gridHeight: Int,
        frameWidth: Int,
        frameHeight: Int,
        pixelThreshold: Int = 14
    ) -> [Int] {
        computeChangedMetrics(
            previous: previous,
            current: current,
            gridWidth: gridWidth,
            gridHeight: gridHeight,
            frameWidth: frameWidth,
            frameHeight: frameHeight,
            pixelThreshold: pixelThreshold,
            skipMenuBarRow: false
        ).rect
    }

    public static func computeChangedMetrics(
        previous: [UInt8],
        current: [UInt8],
        gridWidth: Int,
        gridHeight: Int,
        frameWidth: Int,
        frameHeight: Int,
        pixelThreshold: Int = 15,
        skipMenuBarRow: Bool = true
    ) -> (rect: [Int], ratio: Double) {
        guard previous.count == current.count, previous.count == gridWidth * gridHeight else {
            return ([0, 0, frameWidth, frameHeight], 1.0)
        }
        var minX = gridWidth
        var minY = gridHeight
        var maxX = -1
        var maxY = -1
        var changedCount = 0
        // Skip row 0 (macOS menu-bar clock / ClashX speed meter) and bottom-center Floating Bar zone
        // when skipMenuBarRow is enabled so status/HUD updates never trigger false screen-watch diffs.
        let startY = (skipMenuBarRow && gridHeight > 4) ? 1 : 0
        let barYCut = Int(Double(gridHeight) * 0.76)
        let barXLo = Int(Double(gridWidth) * 0.22)
        let barXHi = Int(Double(gridWidth) * 0.78)

        for y in startY..<gridHeight {
            let row = y * gridWidth
            for x in 0..<gridWidth {
                if skipMenuBarRow && y >= barYCut && x >= barXLo && x < barXHi {
                    continue
                }
                let diff = abs(Int(current[row + x]) - Int(previous[row + x]))
                if diff >= pixelThreshold {
                    changedCount += 1
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        if changedCount == 0 || maxX < minX || maxY < minY {
            return ([0, 0, 0, 0], 0.0)
        }

        let totalCells = max(1, (gridHeight - startY) * gridWidth)
        let ratio = min(1.0, Double(changedCount) / Double(totalCells))

        let scaleX = Double(frameWidth) / Double(gridWidth)
        let scaleY = Double(frameHeight) / Double(gridHeight)
        let rx = max(0, Int(floor(Double(minX) * scaleX)))
        let ry = max(0, Int(floor(Double(minY) * scaleY)))
        let rw = min(frameWidth - rx, max(1, Int(ceil(Double(maxX - minX + 1) * scaleX))))
        let rh = min(frameHeight - ry, max(1, Int(ceil(Double(maxY - minY + 1) * scaleY))))
        return ([rx, ry, rw, rh], ratio)
    }

    private static func downsampleGrayscale(_ image: CGImage, width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        bytes.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(
                data: buf.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) {
                ctx.interpolationQuality = .low
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }
        return bytes
    }
}

/// Clean-room ScreenCaptureKit live screen stream producing JPEG frames and change metadata.
public final class ScreenCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate {
    public var onFrame: ((Data, CapturedFrameMeta) -> Void)?
    public var onError: ((String) -> Void)?

    public private(set) var latestFrameSize: CGSize = .zero
    private let displayStateLock = NSLock()
    private var _activeDisplayId: CGDirectDisplayID = CGMainDisplayID()
    private var _activeDisplayBounds: CGRect = CGDisplayBounds(CGMainDisplayID())
    public var activeDisplayId: CGDirectDisplayID {
        displayStateLock.lock(); defer { displayStateLock.unlock() }
        return _activeDisplayId
    }
    /// Logical (Quartz global) bounds of the display currently being captured.
    public var activeDisplayBounds: CGRect {
        displayStateLock.lock(); defer { displayStateLock.unlock() }
        return _activeDisplayBounds
    }

    private func setActiveDisplay(id: CGDirectDisplayID, bounds: CGRect) {
        displayStateLock.lock()
        _activeDisplayId = id
        _activeDisplayBounds = bounds
        displayStateLock.unlock()
    }

    private let sampleQueue = DispatchQueue(label: "ai.miniskydive.capture", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let diffEstimator = FrameDiffEstimator()

    private var stream: SCStream?
    private var currentFilter: SCContentFilter?
    private var currentConfiguration: SCStreamConfiguration?
    private var sequenceLock = NSLock()
    private var sequence: UInt32 = 0
    private var hasEmittedFirstFrame: Bool = false
    private var includeOwnWindows: Bool = false
    private var maxEdge: Int = 1280
    private var jpegQuality: CGFloat = 0.58
    private var lastEmitTime: CFAbsoluteTime = 0
    private let minIntervalSeconds: CFAbsoluteTime = 0.22 // up to ~4.5 FPS during motion

    public override init() {
        super.init()
    }

    public func currentDisplays() -> [DisplayDescriptor] {
        let screens = NSScreen.screens
        if screens.isEmpty {
            let b = CGDisplayBounds(CGMainDisplayID())
            return [DisplayDescriptor(id: Int(CGMainDisplayID()), width: Int(b.width), height: Int(b.height), scale: 2.0)]
        }
        return screens.map { screen in
            let num = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? Int(CGMainDisplayID())
            return DisplayDescriptor(
                id: num,
                width: Int(screen.frame.width),
                height: Int(screen.frame.height),
                scale: Double(screen.backingScaleFactor)
            )
        }
    }

    public func start(includeOwnWindows: Bool = false) async {
        self.includeOwnWindows = includeOwnWindows
        await stop()

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let mainId = CGMainDisplayID()
            let preferredId = desiredDisplayId() ?? mainId
            guard let display = content.displays.first(where: { $0.displayID == preferredId })
                ?? content.displays.first(where: { $0.displayID == mainId })
                ?? content.displays.first else {
                onError?("没有找到可用的屏幕。")
                return
            }
            let myPid = ProcessInfo.processInfo.processIdentifier
            let excludedApps: [SCRunningApplication] = includeOwnWindows
                ? []
                : content.applications.filter { $0.processID == myPid }

            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let cfg = SCStreamConfiguration()

            let (outW, outH) = Self.scaledDimensions(
                width: display.width,
                height: display.height,
                maxEdge: maxEdge
            )
            cfg.width = outW
            cfg.height = outH
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 8)
            cfg.queueDepth = 3
            cfg.showsCursor = true

            diffEstimator.reset()
            self.hasEmittedFirstFrame = false
            let scStream = SCStream(filter: filter, configuration: cfg, delegate: self)
            try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await scStream.startCapture()
            self.stream = scStream
            self.currentFilter = filter
            self.currentConfiguration = cfg
            setActiveDisplay(id: display.displayID, bounds: CGDisplayBounds(display.displayID))
        } catch {
            onError?("无法查看屏幕，请确认已开启屏幕录制权限。")
        }
    }

    /// Display hosting the frontmost app's front window. Returns nil when the frontmost app is
    /// MiniSkydive itself (so our own panels never yank capture away from the task) or no window
    /// can be resolved.
    private func desiredDisplayId() -> CGDirectDisplayID? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let ownPid = ProcessInfo.processInfo.processIdentifier
        if front.processIdentifier == ownPid { return nil }
        let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let frontPid = Int(front.processIdentifier)
        for info in infos {
            guard (info[kCGWindowOwnerPID as String] as? Int) == frontPid else { continue }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 0 else { continue }
            guard let bDict = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bDict as CFDictionary),
                  rect.width >= 80, rect.height >= 80 else { continue }
            return Self.displayId(containing: rect)
        }
        return nil
    }

    private static func displayId(containing rect: CGRect) -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
        var best: (id: CGDirectDisplayID, area: CGFloat)?
        for id in ids {
            let inter = CGDisplayBounds(id).intersection(rect)
            let area = inter.isNull ? 0 : inter.width * inter.height
            if area > (best?.area ?? 0) { best = (id, area) }
        }
        return best?.id
    }

    /// Switch capture (fresh screenshots + live stream) to the display containing the
    /// frontmost app's window, so multi-monitor setups never leave the agent blind to a
    /// browser/app that opened on another screen.
    private func followFrontmostDisplayIfNeeded() async {
        guard let want = desiredDisplayId(), want != activeDisplayId else { return }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == want }) else { return }
            let myPid = ProcessInfo.processInfo.processIdentifier
            let excludedApps: [SCRunningApplication] = includeOwnWindows
                ? []
                : content.applications.filter { $0.processID == myPid }
            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let cfg = SCStreamConfiguration()
            let (outW, outH) = Self.scaledDimensions(width: display.width, height: display.height, maxEdge: maxEdge)
            cfg.width = outW
            cfg.height = outH
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 8)
            cfg.queueDepth = 3
            cfg.showsCursor = true
            diffEstimator.reset()
            self.hasEmittedFirstFrame = false
            lastEmitTime = 0
            if let existing = stream {
                try? await existing.updateContentFilter(filter)
                try? await existing.updateConfiguration(cfg)
            }
            self.currentFilter = filter
            self.currentConfiguration = cfg
            latestFrameSize = CGSize(width: outW, height: outH)
            setActiveDisplay(id: display.displayID, bounds: CGDisplayBounds(display.displayID))
        } catch {
            // Keep the current display; a failed switch is transient (e.g. space animation).
        }
    }

    public func stop() async {
        guard let existing = stream else { return }
        stream = nil
        currentFilter = nil
        currentConfiguration = nil
        try? await existing.stopCapture()
    }

    private func nextSequence() -> UInt32 {
        sequenceLock.lock()
        defer { sequenceLock.unlock() }
        sequence &+= 1
        return sequence
    }

    /// Capture a single up-to-date screenshot on demand.
    ///
    /// The streaming path is throttled and change-gated (and may not emit at all while a frozen frame is
    /// static), which can leave post-action verification with a stale pre-action frame. This pull path
    /// always captures the current display so the runtime can confirm an action's real visual result.
    public func captureFreshFrame() async -> (Data, CapturedFrameMeta)? {
        await followFrontmostDisplayIfNeeded()
        guard let filter = currentFilter, let cfg = currentConfiguration else { return nil }
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        } catch {
            onError?("屏幕截图失败，请稍后重试。")
            return nil
        }
        let w = image.width
        let h = image.height
        guard w > 0, h > 0, let jpegData = Self.encodeJPEG(image, quality: jpegQuality) else { return nil }
        let seq = nextSequence()
        latestFrameSize = CGSize(width: w, height: h)
        let meta = CapturedFrameMeta(
            sequence: seq,
            displayId: Int(activeDisplayId),
            width: w,
            height: h,
            changedRect: [0, 0, 0, 0],
            changeRatio: 0.0
        )
        return (jpegData, meta)
    }

    public static func scaledDimensions(width: Int, height: Int, maxEdge: Int) -> (Int, Int) {
        guard width > 0, height > 0 else { return (1280, 800) }
        let longest = max(width, height)
        if longest <= maxEdge {
            return (width & ~1, height & ~1)
        }
        let ratio = Double(maxEdge) / Double(longest)
        let w = max(2, Int(round(Double(width) * ratio)) & ~1)
        let h = max(2, Int(round(Double(height) * ratio)) & ~1)
        return (w, h)
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        if (now - lastEmitTime) < minIntervalSeconds { return }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let rect = ciImage.extent
        guard rect.width > 0, rect.height > 0,
              let cgImage = ciContext.createCGImage(ciImage, from: rect) else {
            return
        }

        let w = cgImage.width
        let h = cgImage.height
        let metrics = diffEstimator.changedMetrics(for: cgImage, frameWidth: w, frameHeight: h)

        // Always emit the first frame; afterwards emit on genuine visual change (>=0.4% tiles) or 2.0s heartbeat.
        // The very first frame is a baseline, never a "screen changed" event (otherwise every launch
        // triggers a pointless proactive-watch LLM call at 100% change).
        let isFirst = !hasEmittedFirstFrame
        let hasChange = !isFirst && metrics.ratio >= 0.004
        if !isFirst && !hasChange && (now - lastEmitTime) < 2.0 {
            return
        }

        guard let jpegData = Self.encodeJPEG(cgImage, quality: jpegQuality) else { return }
        lastEmitTime = now
        hasEmittedFirstFrame = true
        let seq = nextSequence()
        latestFrameSize = CGSize(width: w, height: h)

        let meta = CapturedFrameMeta(
            sequence: seq,
            displayId: Int(activeDisplayId),
            width: w,
            height: h,
            changedRect: hasChange ? metrics.rect : [0, 0, 0, 0],
            changeRatio: hasChange ? metrics.ratio : 0.0
        )
        onFrame?(jpegData, meta)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?("屏幕查看已停止。")
    }

    private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, image, opts)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
