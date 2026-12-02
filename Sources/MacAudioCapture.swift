import AppKit
import AVFoundation
import CoreAudio
import Foundation
import os

private let micLog = Logger(subsystem: "com.gotcos.control", category: "mac-recording-mic")

/// Owns only a private, unmuted process tap. This object is never instantiated at app launch.
/// Native resources and converter state are confined to one utility queue; IO only copies to ring.
@available(macOS 14.2, *)
final class MacAudioCapture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.gotcos.control.mac-recording", qos: .utility)
    private let ioQueue = DispatchQueue(label: "com.gotcos.control.mac-recording.io", qos: .userInitiated)
    private let ring = MacAudioRing()
    private var tap: AudioObjectID = kAudioObjectUnknown
    private var aggregate: AudioObjectID = kAudioObjectUnknown
    private var ioProc: AudioDeviceIOProcID?
    private var timer: DispatchSourceTimer?
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var pending = Data()
    private var frames = 0
    private var index = 0
    private var stopped = false
    private var interruption: String?
    private var lastInput = Date()
    private var started = Date()
    /// 0.5.351 (QA W4): when the RECORDING began. A tap restarted by the watchdog is given the original time, so the
    /// two-hour limit counts from the real start and not from the restart.
    private let recordingStartedAt: Date?
    /// 0.5.334: the hearing check (MacRecordingHearing). Raw input since the last chunk, and in all, that was not 0.0.
    private var rawSignalSinceChunk = false
    private var rawSignalEver = false
    private var rawFrames = 0
    private var probed = false
    private let chunk: @Sendable (MacRecordingChunk) -> Bool
    private let failure: @Sendable (String) -> Void
    /// Called once, on the capture queue, after the tap's first `MacRecordingHearing.probeSeconds` of input: whether any
    /// of it was not exactly 0.0. Never blocks the capture.
    private let probe: (@Sendable (Bool) -> Void)?
    /// 0.5.336: the audiogram. Called on the capture queue once per drain tick (every 100 ms) with the RMS of the raw
    /// samples that tick drained, 0 when none arrived. A number only: never samples, never blocks the capture.
    private let level: (@Sendable (Double) -> Void)?

    init(chunk: @escaping @Sendable (MacRecordingChunk) -> Bool, failure: @escaping @Sendable (String) -> Void,
         probe: (@Sendable (Bool) -> Void)? = nil, level: (@Sendable (Double) -> Void)? = nil, recordingStartedAt: Date? = nil) {
        self.chunk = chunk; self.failure = failure; self.probe = probe; self.level = level; self.recordingStartedAt = recordingStartedAt
    }
    /// 0.5.334: whether another app has audio output running now (the hearing check's "something is playing"). nil
    /// when the process list cannot be read. COS itself is excluded (sources() skips this process).
    static func othersPlaying() -> Bool? {
        guard let list = try? sources() else { return nil }
        return !list.isEmpty
    }
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private static func value<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, into value: inout T) throws {
        var address = address(selector); var size = UInt32(MemoryLayout<T>.size)
        try checked(AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value), "Read audio metadata")
    }
    private static func checked(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw MacRecordingError.unavailable("\(operation) failed (\(status)). Check System Settings → Privacy & Security → Screen & System Audio Recording.")
        }
    }
    static func sources() throws -> [MacAudioSource] {
        var address = address(kAudioHardwarePropertyProcessObjectList); var bytes: UInt32 = 0
        try checked(AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes), "List audio apps")
        guard bytes <= 65_536 else { throw MacRecordingError.unavailable("Audio process list is too large.") }
        var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioObjectID>.size)
        try checked(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &bytes, &ids), "List audio apps")
        return ids.compactMap { id in
            var pid: pid_t = 0; var output: UInt32 = 0
            do {
                try value(id, kAudioProcessPropertyPID, into: &pid)
                try value(id, kAudioProcessPropertyIsRunningOutput, into: &output)
                var bundleRef: Unmanaged<CFString>?
                var bundleAddress = Self.address(kAudioProcessPropertyBundleID)
                var bundleSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                try checked(AudioObjectGetPropertyData(id, &bundleAddress, 0, nil, &bundleSize, &bundleRef), "Read audio app")
                let bundle = bundleRef?.takeRetainedValue() as String? ?? ""
                guard output != 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
                let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? bundle
                return .init(id: id, pid: pid, bundleID: bundle, name: name.isEmpty ? "Audio app (\(pid))" : name)
            } catch { return nil }
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func start(source: MacAudioSource) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do { try configure(source); continuation.resume() }
                catch { tearDown(); continuation.resume(throwing: error) }
            }
        }
    }
    /// COS's own audio object, excluded from the global tap so its sounds never enter a meeting. Absent until COS has
    /// played audio, which is fine: nothing to exclude yet.
    private static func ownProcessObject() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown); var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? [object] : []
    }
    private func configure(_ source: MacAudioSource) throws {
        let description: CATapDescription
        if source.isAllMacAudio {
            description = CATapDescription(monoGlobalTapButExcludeProcesses: Self.ownProcessObject())
        } else {
            guard try Self.sources().contains(source) else {
                throw MacRecordingError.unavailable("That audio app has changed or stopped. Refresh and select it again.")
            }
            description = CATapDescription(monoMixdownOfProcesses: [source.id])
        }
        description.name = "COS manual system audio"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try Self.checked(AudioHardwareCreateProcessTap(description, &tap), "Start system audio capture")
        var asbd = AudioStreamBasicDescription()
        try Self.value(tap, kAudioTapPropertyFormat, into: &asbd)
        guard asbd.mFormatID == kAudioFormatLinearPCM, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32, asbd.mChannelsPerFrame == 1,
              asbd.mSampleRate >= 16_000, asbd.mSampleRate <= Double(MacAudioRing.maximumSampleRate),
              let format = AVAudioFormat(streamDescription: &asbd),
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: output) else {
            throw MacRecordingError.unavailable("This app’s audio format is not supported by the manual recording pilot.")
        }
        self.format = format; self.converter = converter
        let device: [String: Any] = [
            kAudioAggregateDeviceNameKey: "COS private recording",
            kAudioAggregateDeviceUIDKey: "com.gotcos.capture.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]
        ]
        try Self.checked(AudioHardwareCreateAggregateDevice(device as CFDictionary, &aggregate), "Create private audio capture")
        let ring = ring
        try Self.checked(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, ioQueue) { _, input, _, _, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            if buffers.isEmpty || (buffers.count == 1 && buffers[0].mDataByteSize == 0) { return }
            guard buffers.count == 1, let data = buffers[0].mData else { ring.rejectFormat(); return }
            ring.push(bytes: data, count: Int(buffers[0].mDataByteSize))
        }, "Attach audio capture")
        try Self.checked(AudioDeviceStart(aggregate, ioProc), "Begin audio capture")
        let now = Date()
        started = recordingStartedAt ?? now; lastInput = now
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.drainOrFail() }
        self.timer = timer; timer.resume()
    }
    private func drainOrFail() {
        guard !stopped else { return }
        do {
            if let reason = ring.interruption { throw MacRecordingError.unavailable(reason) }
            try drain()
            guard Date().timeIntervalSince(lastInput) < 15 else {
                throw MacRecordingError.unavailable("Recording stopped: no audio buffers arrived for 15 seconds. Check the selected app and system audio permission.")
            }
            guard !MacRecordingLimit.reached(startedAt: started) else {
                throw MacRecordingError.unavailable(MacRecordingInterruption.pilotLimit)
            }
        } catch {
            interruption = error.localizedDescription
            stopped = true; tearDown(); try? drain(); emitPartial(); failure(error.localizedDescription)
        }
    }
    private func drain() throws {
        guard let format, let converter else { return }
        // 0.5.336: the tick's level, from the same float samples the hearing check reads (sum of squares, then RMS).
        var squares = 0.0, samples = 0
        defer { if let level { level(samples > 0 ? (squares / Double(samples)).squareRoot() : 0) } }
        while let raw = ring.pop() {
            guard raw.count % 4 == 0, let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(raw.count / 4)) else {
                throw MacRecordingError.unavailable("The captured audio buffer is invalid.")
            }
            input.frameLength = input.frameCapacity
            guard let data = input.floatChannelData?[0] else { throw MacRecordingError.unavailable("Audio conversion could not read the input.") }
            raw.withUnsafeBytes { data.update(from: $0.bindMemory(to: Float.self).baseAddress!, count: raw.count / 4) }
            if !rawSignalSinceChunk, MacRecordingSignal.hasRawSignal(UnsafeBufferPointer(start: data, count: raw.count / 4)) {
                rawSignalSinceChunk = true; rawSignalEver = true
            }
            if level != nil {
                squares += MacRecordingSignal.sumOfSquares(UnsafeBufferPointer(start: data, count: raw.count / 4)); samples += raw.count / 4
            }
            rawFrames += raw.count / 4
            if !probed, Double(rawFrames) >= format.sampleRate * MacRecordingHearing.probeSeconds {
                probed = true; probe?(rawSignalEver)
            }
            var supplied = false
            guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(ceil(Double(input.frameLength) * 16_000 / format.sampleRate)) + 64) else {
                throw MacRecordingError.unavailable("Audio conversion could not allocate a bounded output buffer.")
            }
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true; state.pointee = .haveData; return input
            }
            guard status != .error, error == nil, let samples = output.int16ChannelData?[0] else {
                throw MacRecordingError.unavailable("Audio resampling failed; earlier chunks are retained.")
            }
            lastInput = Date()
            pending.append(Data(bytes: samples, count: Int(output.frameLength) * 2))
            let size = MacRecordingWAV.framesPerChunk * 2
            while pending.count >= size {
                let data = Data(pending.prefix(size)); pending.removeFirst(size)
                frames += size / 2
                let signal = rawSignalSinceChunk; rawSignalSinceChunk = false
                guard chunk(.init(index: index, pcm: data, endFrame: frames, rawSignal: signal)) else {
                    throw MacRecordingError.unavailable("Local audio storage fell behind. This recording is incomplete; earlier chunks are retained.")
                }
                index += 1
            }
        }
    }
    private func emitPartial() {
        guard !pending.isEmpty else { return }
        frames += pending.count / 2
        let signal = rawSignalSinceChunk; rawSignalSinceChunk = false
        if !chunk(.init(index: index, pcm: pending, endFrame: frames, rawSignal: signal)) {
            interruption = interruption ?? "Local audio storage fell behind. This recording is incomplete; earlier chunks are retained."
        }
        pending.removeAll()
    }
    private func tearDown() {
        timer?.cancel(); timer = nil
        if aggregate != kAudioObjectUnknown, let ioProc {
            AudioDeviceStop(aggregate, ioProc); AudioDeviceDestroyIOProcID(aggregate, ioProc)
        }
        ioProc = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = kAudioObjectUnknown }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = kAudioObjectUnknown }
    }
    /// 0.5.336: the chunk still open (the index it will be stored under) and its PCM so far, for the grey line's preview.
    /// A copy, on the capture queue; nil once stopped or before any audio.
    func openChunk() async -> (index: Int, pcm: Data)? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: stopped || pending.isEmpty ? nil : (index, Data(pending)))
            }
        }
    }
    func stop() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if !stopped {
                    stopped = true; tearDown()
                    if let reason = ring.interruption { interruption = reason }
                    do { try drain() } catch { interruption = interruption ?? error.localizedDescription }
                    emitPartial()
                }
                continuation.resume(returning: interruption)
            }
        }
    }
}

/// 0.5.431: the Mac recording's microphone track (MacRecordingMic). Its own AVAudioEngine on the default input, never
/// the system tap, never mixed: 16 kHz mono PCM16 in 6 s chunks with their own sequence. macOS voice processing (echo
/// cancellation) is on by default so the speakers' sound is taken out before it reaches the track; the server also
/// drops a line that only repeats the remote side. A device change (headphones in or out, mid-call) rebuilds the tap on
/// the new device and pads the gap with silence, so the track stays on the recording's clock. If the microphone cannot
/// go on, the system recording goes on without it and `failure` says so once.
final class MacMicCapture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.gotcos.control.mac-recording.mic", qos: .utility)
    private let engineLock = NSRecursiveLock()
    private let engine = AVAudioEngine()
    private let buffer = MacMicBuffer()
    private var converter: MacMicConverter?
    private var observer: NSObjectProtocol?
    private var timer: DispatchSourceTimer?
    private var tapped = false
    private var pending = Data()
    private var frames = 0
    private var index = 0
    private var stopped = false
    private var failed = false
    private var restarting = false
    /// A device change rebuilds the tap; enabling voice processing can itself post a change, so changes within a second
    /// of an open are ignored, and a microphone that keeps changing (more than `maximumRestarts`) ends the track.
    private var openedAt = Date.distantPast
    private var restarts = 0
    static let maximumRestarts = 20
    private let anchor: Date
    private let echoCancel: Bool
    private let chunk: @Sendable (MacRecordingChunk) -> Bool
    private let failure: @Sendable (String) -> Void
    /// Whether voice processing is actually on (it can be refused by the device); logs only.
    private(set) var echoCancelled = false

    /// `anchor` is when the recording began: the track's frame 0.
    init(anchor: Date, echoCancel: Bool, chunk: @escaping @Sendable (MacRecordingChunk) -> Bool, failure: @escaping @Sendable (String) -> Void) {
        self.anchor = anchor; self.echoCancel = echoCancel; self.chunk = chunk; self.failure = failure
    }
    /// Whether this Mac has any audio input device at all.
    static func hasInput() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr && device != kAudioObjectUnknown
    }
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    do { try openEngine(echo: echoCancel) }
                    catch where echoCancel {
                        // Some inputs refuse voice processing only at start: record without it rather than not at all.
                        closeEngine()
                        micLog.notice("voice processing start refused, opening without it")
                        try openEngine(echo: false)
                    }
                    let timer = DispatchSource.makeTimerSource(queue: queue)
                    timer.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
                    timer.setEventHandler { [weak self] in self?.drain() }
                    self.timer = timer; timer.resume()
                    continuation.resume()
                } catch { closeEngine(); continuation.resume(throwing: error) }
            }
        }
    }
    private func openEngine(echo: Bool) throws {
        engineLock.lock(); defer { engineLock.unlock() }
        let input = engine.inputNode
        if !echo, input.isVoiceProcessingEnabled { try? input.setVoiceProcessingEnabled(false) }
        echoCancelled = false
        if echo {
            // Echo cancellation against what this Mac plays. Other apps' audio is not ducked (the call must stay audible).
            do {
                try input.setVoiceProcessingEnabled(true)
                if #available(macOS 14.0, *) {
                    input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                }
                echoCancelled = true
            } catch { echoCancelled = false; micLog.notice("voice processing refused, recording without it") }
        }
        // The tap uses the device's own format, read now (0.5.329: tapping with any other format raises an uncatchable exception).
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let avConverter = AVAudioConverter(from: format, to: target) else {
            throw MacRecordingError.unavailable("the microphone format is unavailable")
        }
        let box = MacMicConverter(converter: avConverter, target: target, buffer: buffer)
        converter = box
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { @Sendable pcm, _ in box.consume(pcm) }
        tapped = true
        let queue = self.queue
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { @Sendable [weak self] _ in
            queue.async { [weak self] in self?.restart() }
        }
        engine.prepare()
        try engine.start()
        openedAt = Date()
    }
    private func closeEngine() {
        engineLock.lock(); defer { engineLock.unlock() }
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        converter?.finish(); converter = nil
    }
    /// Headphones in or out mid-call: the same engine on the new default input, once per change.
    private func restart() {
        guard !stopped, !failed, !restarting, Date().timeIntervalSince(openedAt) > 1 else { return }
        restarts += 1
        guard restarts <= Self.maximumRestarts else { fail("The microphone kept changing and was stopped."); return }
        restarting = true; defer { restarting = false }
        drain()
        let echo = echoCancelled
        closeEngine()
        do { try openEngine(echo: echo); micLog.notice("input changed, track continues") }
        catch { fail("The microphone changed and could not be reopened (\(error.localizedDescription)).") }
    }
    /// Once: the microphone ends here, what it heard so far is kept, and the recording goes on without it.
    private func fail(_ reason: String) {
        guard !failed, !stopped else { return }
        timer?.cancel(); timer = nil
        closeEngine()
        _ = buffer.takeFailure()
        if emit() { emitPartial() }
        failed = true
        micLog.error("microphone track ended: \(reason, privacy: .public)")
        failure(reason)
    }
    private func drain() {
        guard !failed, !stopped else { return }
        if let reason = buffer.takeFailure() { fail(reason); return }
        if !emit() { fail("Local storage fell behind on the microphone track.") }
    }
    /// Moves buffered PCM into whole chunks. False when the writer refused one (storage fell behind).
    private func emit() -> Bool {
        let data = buffer.take()
        let elapsed = Date().timeIntervalSince(anchor)
        // Keep the track on the recording's clock: a late start or a device change is silence, not a time shift.
        let pad = MacRecordingMic.padFrames(elapsedSeconds: elapsed - Double(data.count / 2) / 16_000, emittedFrames: frames + pending.count / 2)
        if pad > 0 { pending.append(Data(count: pad * 2)) }
        pending.append(data)
        let size = MacRecordingWAV.framesPerChunk * 2
        while pending.count >= size {
            let piece = Data(pending.prefix(size)); pending.removeFirst(size)
            frames += size / 2
            guard chunk(.init(index: index, pcm: piece, endFrame: frames, rawSignal: true)) else { return false }
            index += 1
        }
        return true
    }
    private func emitPartial() {
        guard !pending.isEmpty else { return }
        frames += pending.count / 2
        _ = chunk(.init(index: index, pcm: pending, endFrame: frames, rawSignal: true))
        index += 1
        pending.removeAll()
    }
    /// Stops the microphone and hands over its last partial chunk. Safe to call twice.
    func stop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if !stopped && !failed {
                    timer?.cancel(); timer = nil
                    closeEngine()
                    _ = buffer.takeFailure()
                    if emit() { emitPartial() }
                }
                stopped = true
                continuation.resume()
            }
        }
    }
}

/// The tap's 16 kHz PCM between drains. Bounded: a drain that stops running cannot grow memory past ~30 s.
private final class MacMicBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var failure: String?
    func append(_ bytes: Data) {
        lock.lock(); defer { lock.unlock() }
        if data.count + bytes.count > 16_000 * 2 * 30 { failure = failure ?? "The microphone track fell behind."; return }
        data.append(bytes)
    }
    func fail(_ reason: String) { lock.lock(); failure = failure ?? reason; lock.unlock() }
    func take() -> Data { lock.lock(); defer { lock.unlock() }; let out = data; data = Data(); return out }
    func takeFailure() -> String? { lock.lock(); defer { lock.unlock() }; let out = failure; failure = nil; return out }
}

/// AVAudioEngine calls a tap serially; no IO here. Same conversion as dictation's (MacDictation.swift DictationConverter).
private final class MacMicConverter: @unchecked Sendable {
    let converter: AVAudioConverter
    let target: AVAudioFormat
    let buffer: MacMicBuffer
    private let lock = NSLock()
    private var finished = false
    init(converter: AVAudioConverter, target: AVAudioFormat, buffer: MacMicBuffer) { self.converter = converter; self.target = target; self.buffer = buffer }
    func finish() {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096) else { return }
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, state in state.pointee = .endOfStream; return nil }
        guard status != .error, failure == nil, output.frameLength > 0, let data = output.int16ChannelData?[0] else { return }
        buffer.append(Data(bytes: data, count: Int(output.frameLength) * 2))
    }
    func consume(_ input: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * 16_000 / input.format.sampleRate) + 32)
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { buffer.fail("Microphone conversion failed."); return }
        var supplied = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true; state.pointee = .haveData; return input
        }
        guard status != .error, failure == nil else { buffer.fail("Microphone conversion failed."); return }
        guard let data = output.int16ChannelData?[0] else { return }
        buffer.append(Data(bytes: data, count: Int(output.frameLength) * 2))
    }
}
