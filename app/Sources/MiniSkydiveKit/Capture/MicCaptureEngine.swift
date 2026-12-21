import AVFoundation
import AudioToolbox
import Foundation
import MiniSkydiveObjC

/// Native AVAudioEngine microphone streamer outputting 24 kHz mono PCM16 chunks
/// with optional macOS hardware Acoustic Echo Cancellation (AEC) and live RMS levels.
///
/// Designed to degrade gracefully on Macs without any audio input device: every
/// AVFoundation call is wrapped in an Objective-C exception boundary and no lock is
/// ever held while touching AVAudioEngine, so a missing microphone can never leak a
/// lock or deadlock the main thread. Text input keeps working and a microphone is
/// picked up automatically when one is connected later.
public final class MicCaptureEngine {
    public var onPCMChunk: ((Data, Float) -> Void)?
    public var onError: ((String) -> Void)?
    /// Fired (debounced, off the main thread) when audio input hardware changes,
    /// e.g. a headset is plugged in or removed.
    public var onInputDevicesChanged: (() -> Void)?
    public var echoCancellation: Bool = false

    private struct RenderPipeline {
        let converter: AVAudioConverter
        let activeInputFormat: AVAudioFormat
        let monoSourceFormat: AVAudioFormat?
    }

    private let stateLock = NSLock()
    private let controlQueue = DispatchQueue(label: "ai.miniskydive.mic.control", qos: .userInitiated)
    private let deviceQueue = DispatchQueue(label: "ai.miniskydive.mic.devices", qos: .utility)

    private var _isRunning = false
    private var _isMuted = false
    private var _voiceProcessingActive = false
    private var isRequestingPermission = false
    private var hasReportedUnavailable = false

    private var engine: AVAudioEngine?
    private var pipeline: RenderPipeline?
    private let targetFormat: AVAudioFormat
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var lastDefaultInputDevice: AudioDeviceID = 0
    private var pendingDeviceNotification: DispatchWorkItem?

    public init() {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 24_000,
            channels: 1,
            interleaved: true
        )!
        self.lastDefaultInputDevice = Self.currentDefaultInputDeviceID()
        installAudioDeviceListeners()
    }

    deinit {
        pendingDeviceNotification?.cancel()
        for (address, block) in deviceListeners {
            var addr = address
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &addr, deviceQueue, block
            )
        }
        if let eng = engine {
            _ = MSRunCatchingObjCException {
                eng.inputNode.removeTap(onBus: 0)
                eng.stop()
            }
        }
    }

    // MARK: Public state

    public var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isRunning
    }

    public var isMuted: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _isMuted
        }
        set {
            stateLock.lock()
            _isMuted = newValue
            stateLock.unlock()
        }
    }

    public var voiceProcessingActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _voiceProcessingActive
    }

    /// True when macOS reports at least one audio input device.
    public static func hasAudioInputDevice() -> Bool {
        if AVCaptureDevice.default(for: .audio) != nil { return true }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        return status == noErr && deviceID != AudioDeviceID(kAudioObjectUnknown)
    }

    // MARK: Lifecycle (serialized off the main thread)

    public func start() {
        controlQueue.async { [weak self] in self?.performStart() }
    }

    public func stop() {
        controlQueue.async { [weak self] in self?.performStop() }
    }

    /// Tear down the current engine and start again with the current default input.
    public func restart() {
        controlQueue.async { [weak self] in
            self?.performStop()
            self?.performStart()
        }
    }

    private func performStart() {
        stateLock.lock()
        let alreadyRunning = _isRunning
        stateLock.unlock()
        if alreadyRunning { return }

        // On Macs with no audio input hardware (e.g. a headless Mac mini before a
        // headset is connected) stop right here: no permission prompt, no AVAudioEngine
        // call, no error — text input keeps working and a later hot-plug is picked up.
        guard Self.hasAudioInputDevice() else {
            reportUnavailable("未检测到麦克风，语音输入暂不可用；你仍然可以直接输入文字。接入麦克风后会自动恢复语音。", dedupe: true)
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted:
            reportUnavailable("还没有麦克风权限，请到「系统设置 → 隐私与安全性 → 麦克风」中开启。", dedupe: false)
            return
        case .notDetermined:
            stateLock.lock()
            if isRequestingPermission {
                stateLock.unlock()
                return
            }
            isRequestingPermission = true
            stateLock.unlock()
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                guard let self else { return }
                self.stateLock.lock()
                self.isRequestingPermission = false
                self.stateLock.unlock()
                if granted {
                    self.start()
                } else {
                    self.reportUnavailable("还没有麦克风权限，请到「系统设置 → 隐私与安全性 → 麦克风」中开启。", dedupe: false)
                }
            }
            return
        case .authorized:
            break
        @unknown default:
            break
        }

        // Build a fresh engine every start. Every AVFoundation call runs inside an
        // Objective-C exception guard and WITHOUT holding stateLock, so a thrown
        // NSException (e.g. installTap with no input device) can never leak a lock.
        var newEngine: AVAudioEngine?
        var newPipeline: RenderPipeline?
        var newVoiceProcessing = false
        var failureMessage: String?
        let target = self.targetFormat
        let wantEchoCancellation = self.echoCancellation
        let tapHandler: (AVAudioPCMBuffer, AVAudioTime) -> Void = { [weak self] buffer, _ in
            self?.processInputBuffer(buffer)
        }

        let objcError: String? = MSRunCatchingObjCException {
            let eng = AVAudioEngine()
            let inputNode = eng.inputNode

            if wantEchoCancellation {
                // Voice processing can be unsupported on some devices; fall back to raw input.
                let vpError = MSRunCatchingObjCException {
                    do {
                        try inputNode.setVoiceProcessingEnabled(true)
                        inputNode.isVoiceProcessingBypassed = false
                        inputNode.isVoiceProcessingAGCEnabled = true
                        inputNode.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                            enableAdvancedDucking: false,
                            duckingLevel: .min
                        )
                        newVoiceProcessing = true
                    } catch {
                        NSLog("MiniSkydive：语音处理回声消除不可用（%@），将使用原始麦克风输入", error.localizedDescription)
                    }
                }
                if vpError != nil { newVoiceProcessing = false }
            }

            let hwFormat = inputNode.outputFormat(forBus: 0)
            guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
                failureMessage = "未检测到麦克风，语音输入暂不可用；你仍然可以直接输入文字。接入麦克风后会自动恢复语音。"
                return
            }
            guard let pipe = Self.makeRenderPipeline(for: hwFormat, target: target) else {
                failureMessage = "麦克风音频格式不受支持，暂时无法启用语音输入；你仍然可以直接输入文字。"
                return
            }
            newPipeline = pipe

            let tapBufferFrames = AVAudioFrameCount(max(512, Int(hwFormat.sampleRate * 0.04)))
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: tapBufferFrames, format: hwFormat, block: tapHandler)
            eng.prepare()
            do {
                try eng.start()
            } catch {
                failureMessage = "麦克风暂时不可用，请检查系统设置中的麦克风权限；你仍然可以直接输入文字。"
                return
            }
            newEngine = eng
        }

        guard objcError == nil, failureMessage == nil, let startedEngine = newEngine else {
            if let objcError {
                NSLog("MiniSkydive：麦克风启动失败（%@）", objcError)
            }
            stateLock.lock()
            _isRunning = false
            _voiceProcessingActive = false
            stateLock.unlock()
            let msg = failureMessage ?? "未检测到可用的麦克风，语音输入暂不可用；你仍然可以直接输入文字。接入麦克风后会自动恢复语音。"
            reportUnavailable(msg, dedupe: true)
            return
        }

        stateLock.lock()
        engine = startedEngine
        pipeline = newPipeline
        _voiceProcessingActive = newVoiceProcessing
        _isRunning = true
        hasReportedUnavailable = false
        stateLock.unlock()
    }

    private func performStop() {
        stateLock.lock()
        let eng = engine
        engine = nil
        pipeline = nil
        _isRunning = false
        _voiceProcessingActive = false
        stateLock.unlock()
        guard let eng else { return }
        _ = MSRunCatchingObjCException {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }
    }

    private func reportUnavailable(_ message: String, dedupe: Bool) {
        stateLock.lock()
        if dedupe && hasReportedUnavailable {
            stateLock.unlock()
            return
        }
        hasReportedUnavailable = true
        stateLock.unlock()
        onError?(message)
    }

    // MARK: Audio device hot-plug notifications

    private static func currentDefaultInputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private func installAudioDeviceListeners() {
        // Listen ONLY to the default-input-device selector and ignore notifications that do not
        // actually change it. AVAudioEngine voice-processing setup itself can poke CoreAudio and
        // listening to the broad device list caused an endless restart -> no audio chunks loop.
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleInputDevicesChangedNotification()
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, deviceQueue, block) == noErr {
            deviceListeners.append((address, block))
        }
    }

    /// Runs on `deviceQueue`; ignores self-triggered notifications and debounces bursts.
    private func scheduleInputDevicesChangedNotification() {
        let current = Self.currentDefaultInputDeviceID()
        guard current != lastDefaultInputDevice else { return }
        lastDefaultInputDevice = current
        pendingDeviceNotification?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.onInputDevicesChanged?()
        }
        pendingDeviceNotification = work
        deviceQueue.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    // MARK: Audio conversion

    private static func makeRenderPipeline(for input: AVAudioFormat, target: AVAudioFormat) -> RenderPipeline? {
        // Apple Silicon VoiceProcessingIO exposes multi-channel (e.g. 7-ch) deinterleaved Float32
        // without a channel layout; AVAudioConverter silently outputs all zeros unless we extract
        // channel 0 (the AEC-processed mono voice stream) first.
        if input.channelCount > 1,
           input.commonFormat == .pcmFormatFloat32,
           !input.isInterleaved,
           let mono = AVAudioFormat(standardFormatWithSampleRate: input.sampleRate, channels: 1),
           let conv = AVAudioConverter(from: mono, to: target) {
            return RenderPipeline(converter: conv, activeInputFormat: input, monoSourceFormat: mono)
        }
        if let conv = AVAudioConverter(from: input, to: target) {
            if input.channelCount > 1 {
                conv.channelMap = [0]
            }
            return RenderPipeline(converter: conv, activeInputFormat: input, monoSourceFormat: nil)
        }
        return nil
    }

    private func pipeline(for format: AVAudioFormat) -> RenderPipeline? {
        stateLock.lock()
        let existing = pipeline
        stateLock.unlock()
        if let existing, existing.activeInputFormat == format { return existing }
        guard let fresh = Self.makeRenderPipeline(for: format, target: targetFormat) else { return nil }
        stateLock.lock()
        if _isRunning { pipeline = fresh }
        stateLock.unlock()
        return fresh
    }

    private func processInputBuffer(_ inputBuffer: AVAudioPCMBuffer) {
        stateLock.lock()
        let muted = _isMuted
        stateLock.unlock()
        if muted {
            onPCMChunk?(Data(), 0)
            return
        }
        guard let active = pipeline(for: inputBuffer.format) else { return }

        var source = inputBuffer
        if let monoFmt = active.monoSourceFormat,
           let src = inputBuffer.floatChannelData,
           inputBuffer.frameLength > 0,
           let monoBuf = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: inputBuffer.frameLength),
           let dst = monoBuf.floatChannelData {
            monoBuf.frameLength = inputBuffer.frameLength
            memcpy(dst[0], src[0], Int(inputBuffer.frameLength) * MemoryLayout<Float>.size)
            source = monoBuf
        }

        let ratio = targetFormat.sampleRate / max(1.0, source.format.sampleRate)
        let capacity = AVAudioFrameCount(max(256, Int(ceil(Double(source.frameLength) * ratio)) + 64))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var supplied = false
        var convError: NSError?
        let status = active.converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return source
        }

        guard status != .error, convError == nil, outBuffer.frameLength > 0,
              let channelPtr = outBuffer.int16ChannelData?[0] else {
            return
        }

        let sampleCount = Int(outBuffer.frameLength)
        let byteCount = sampleCount * MemoryLayout<Int16>.size
        let pcmData = Data(bytes: channelPtr, count: byteCount)

        var sumSq: Double = 0
        for i in 0..<sampleCount {
            let s = Double(channelPtr[i]) / 32768.0
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Double(max(1, sampleCount)))
        let visualLevel = Float(min(1.0, rms * 6.5))

        onPCMChunk?(pcmData, visualLevel)
    }
}
