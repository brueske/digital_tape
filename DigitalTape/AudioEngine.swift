import AVFoundation
import Accelerate
import CoreAudio

// Samples per full disk revolution at rate = 1.0
let SPR: Int = 44100 * 4

final class AudioEngine: ObservableObject {

    // MARK: – Published (main-thread only)
    @Published private(set) var position:      Int         = 0
    @Published private(set) var tapeLength:    Int         = 0
    @Published private(set) var state:         EngineState = .stopped
    @Published private(set) var waveformPeaks: [Float]     = []
    @Published private(set) var sampleRate:    Double      = 48000
    @Published private(set) var inputSilent:   Bool        = false
    @Published private(set) var displayRate:   Double      = 0     // samples per output sample (mirrored ~30 Hz)

    enum EngineState { case stopped, recording, playing }

    static let WAVE_BINS = 600

    // MARK: – Tape storage (manually-managed so the audio thread can read by raw pointer)
    private var tapeBuffer:   UnsafeMutablePointer<Float>!
    private var tapeCapacity: Int = 0
    private var tapeLength_:  Int = 0

    // Play / write heads
    private var readPos_:  Double = 0     // fractional, advances by `rate_` per output sample
    private var writePos_: Int    = 0     // integer, advances by 1 per input sample during record

    // Rate control
    private var rate_:          Double = 0   // current effective rate driving the source node
    private var transportRate:  Double = 0   // rate the transport buttons want
    private var ffActive   = false
    private var rwActive   = false
    private var diskHeld   = false           // disk has taken over rate

    private let lock = NSLock()

    // MARK: – Audio graph
    private let avEngine    = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var stereoFmt:  AVAudioFormat?
    private var isTapping = false

    // MARK: – Timers
    private var positionTimer: Timer?
    private var peakTimer:     Timer?

    // MARK: – Silence detection
    private var silentBufferCount = 0
    private static let SILENT_PEAK_THRESHOLD: Float = 0.0015
    private static let SILENT_BUFFERS_FOR_HINT      = 22

    // MARK: – Resume after disk-hold during record
    private var heldPriorState: EngineState = .stopped

    // MARK: – FF / RW preset rates
    private static let FAST_RATE: Double = 4.0

    // MARK: – Init / Deinit

    init() {
        // 5 minutes @ 48 kHz mono ≈ 22 MB. Doubles on overflow.
        let initial = 48_000 * 60 * 5
        tapeBuffer  = .allocate(capacity: initial)
        tapeBuffer.initialize(repeating: 0, count: initial)
        tapeCapacity = initial
    }

    deinit {
        positionTimer?.invalidate()
        peakTimer?.invalidate()
        tapeBuffer?.deallocate()
    }

    // MARK: – Engine configuration (idempotent)

    private func ensureEngineConfigured() {
        guard sourceNode == nil || !avEngine.isRunning else { return }

        if avEngine.isRunning { avEngine.stop() }

        // Steer the input node to a real hardware input (skip BlackHole etc).
        applyPreferredInputDevice()

        let input = avEngine.inputNode
        let inFmt = input.inputFormat(forBus: 0)
        var sr = inFmt.sampleRate
        if sr <= 0 || inFmt.channelCount == 0 {
            NSLog("DigitalTape: input format unavailable — falling back to 48 kHz")
            sr = 48000
        }
        sampleRate = sr

        let stereo = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
        stereoFmt = stereo

        // Build the source node fresh (its format is baked in)
        if let old = sourceNode {
            avEngine.disconnectNodeOutput(old)
            avEngine.detach(old)
        }
        let node = AVAudioSourceNode(format: stereo) { [weak self] _, _, frameCount, ablOpaque in
            return self?.renderAudio(frameCount: Int(frameCount), ablOpaque: ablOpaque) ?? noErr
        }
        sourceNode = node
        avEngine.attach(node)
        avEngine.connect(node, to: avEngine.mainMixerNode, format: stereo)

        do {
            try avEngine.start()
        } catch {
            NSLog("DigitalTape: avEngine.start() failed: \(error)")
            return
        }

        startPositionTimer()
        NSLog("DigitalTape: engine configured at \(sr) Hz")
    }

    // MARK: – Render (audio thread)

    private func renderAudio(frameCount: Int,
                             ablOpaque: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let abl = UnsafeMutableAudioBufferListPointer(ablOpaque)
        guard let leftRaw = abl[0].mData else { return noErr }
        let left = leftRaw.assumingMemoryBound(to: Float.self)
        let right: UnsafeMutablePointer<Float>?
        if abl.count > 1, let rRaw = abl[1].mData {
            right = rRaw.assumingMemoryBound(to: Float.self)
        } else { right = nil }

        lock.lock()
        let rate = rate_
        var pos  = readPos_
        let len  = tapeLength_
        let tape = tapeBuffer!

        if abs(rate) < 1e-9 || len < 2 {
            // Stopped or no tape — emit silence; don't advance position
            for i in 0..<frameCount {
                left[i]   = 0
                right?[i] = 0
            }
        } else {
            let maxIdx = len - 2     // need idx and idx+1 in bounds
            for i in 0..<frameCount {
                if pos < 0 {
                    pos = 0
                    left[i]   = 0
                    right?[i] = 0
                } else if pos > Double(maxIdx) {
                    pos = Double(len)
                    left[i]   = 0
                    right?[i] = 0
                } else {
                    let idx  = Int(pos)
                    let frac = Float(pos - Double(idx))
                    let s0   = tape[idx]
                    let s1   = tape[idx + 1]
                    let s    = s0 + (s1 - s0) * frac
                    left[i]   = s
                    right?[i] = s
                    pos += rate
                }
            }
        }
        readPos_ = pos
        lock.unlock()
        return noErr
    }

    // MARK: – Position / display mirror (30 Hz)

    private func startPositionTimer() {
        positionTimer?.invalidate()
        positionTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0,
                                             repeats: true) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            let recording = (self.state == .recording)
            let p: Int = recording ? self.writePos_
                                   : max(0, min(Int(self.readPos_), self.tapeLength_))
            let l = self.tapeLength_
            let r = self.rate_
            self.lock.unlock()
            if self.position    != p { self.position    = p }
            if self.tapeLength  != l { self.tapeLength  = l }
            if self.displayRate != r { self.displayRate = r }
        }
    }

    // MARK: – Transport API

    func play() {
        ensureEngineConfigured()
        stopInputTap()

        lock.lock()
        // Auto-rewind from end so play after recording does something
        if readPos_ >= Double(tapeLength_) { readPos_ = 0 }
        transportRate = 1.0
        rate_ = effectiveRate_locked()
        lock.unlock()

        state = .playing
        startPeakTimer()
    }

    func record() {
        ensureEngineConfigured()

        lock.lock()
        if readPos_ > Double(tapeLength_) { readPos_ = Double(tapeLength_) }
        writePos_ = max(0, Int(readPos_))
        transportRate = 1.0
        rate_ = effectiveRate_locked()
        lock.unlock()

        startInputTap()
        state = .recording
        startPeakTimer()
    }

    func stop() {
        stopInputTap()
        lock.lock()
        transportRate = 0
        ffActive = false; rwActive = false
        rate_ = effectiveRate_locked()
        lock.unlock()
        state = .stopped
        if inputSilent { inputSilent = false }
        refreshPeaksNow()
    }

    func setFastForward(_ active: Bool) {
        lock.lock()
        ffActive = active
        rate_ = effectiveRate_locked()
        lock.unlock()
    }

    func setRewind(_ active: Bool) {
        lock.lock()
        rwActive = active
        rate_ = effectiveRate_locked()
        lock.unlock()
    }

    // MARK: – Disk API (press → spin → release)

    func diskGrab() {
        ensureEngineConfigured()
        diskHeld = true
        if state == .recording {
            // Don't overwrite while the user scrubs
            heldPriorState = .recording
            stopInputTap()
            state = .stopped
        } else {
            heldPriorState = state
        }
        lock.lock()
        rate_ = 0   // until first spin event lands
        lock.unlock()
    }

    /// `degreesPerSecond` may be positive (forward) or negative (reverse).
    func diskSpin(degreesPerSecond: Double) {
        guard diskHeld else { return }
        lock.lock()
        let samplesPerSec = degreesPerSecond / 360.0 * Double(SPR)
        rate_ = samplesPerSec / sampleRate
        lock.unlock()
    }

    func diskRelease() {
        diskHeld = false
        let resumeRecording = (heldPriorState == .recording)
        heldPriorState = .stopped

        if resumeRecording {
            record()   // restart recording at the new (scrubbed) position
        } else {
            lock.lock()
            rate_ = effectiveRate_locked()
            lock.unlock()
        }
    }

    // MARK: – Eject / new tape

    func newTape() {
        stopInputTap()
        lock.lock()
        if tapeLength_ > 0 {
            for i in 0..<tapeLength_ { tapeBuffer[i] = 0 }
        }
        tapeLength_    = 0
        readPos_       = 0
        writePos_      = 0
        rate_          = 0
        transportRate  = 0
        ffActive = false; rwActive = false
        lock.unlock()

        position      = 0
        tapeLength    = 0
        waveformPeaks = []
        displayRate   = 0
        state         = .stopped
    }

    // MARK: – Seek (waveform click)

    func seek(to sample: Int) {
        lock.lock()
        let c = max(0, min(sample, tapeLength_))
        readPos_  = Double(c)
        writePos_ = c
        lock.unlock()
        position = c
    }

    // MARK: – Effective rate calculation (must be called under `lock`)

    private func effectiveRate_locked() -> Double {
        if diskHeld { return rate_ }    // disk drives rate directly
        if rwActive { return -AudioEngine.FAST_RATE }
        if ffActive { return  AudioEngine.FAST_RATE }
        return transportRate
    }

    // MARK: – Input tap (recording)

    private func startInputTap() {
        guard !isTapping else { return }
        let input = avEngine.inputNode
        let inFmt = input.inputFormat(forBus: 0)
        guard inFmt.sampleRate > 0, inFmt.channelCount > 0 else {
            NSLog("DigitalTape: input tap aborted — invalid format")
            return
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFmt) { [weak self] buf, _ in
            self?.handleInput(buf, format: inFmt)
        }
        isTapping = true
    }

    private func stopInputTap() {
        if isTapping {
            avEngine.inputNode.removeTap(onBus: 0)
            isTapping = false
            silentBufferCount = 0
        }
    }

    private func handleInput(_ buf: AVAudioPCMBuffer, format: AVAudioFormat) {
        guard let ch = buf.floatChannelData else { return }
        let n   = Int(buf.frameLength)
        let nCh = Int(format.channelCount)

        var mono = [Float](repeating: 0, count: n)
        for c in 0..<nCh {
            let src = ch[c]
            for i in 0..<n { mono[i] += src[i] }
        }
        if nCh > 1 {
            var inv = 1.0 / Float(nCh)
            vDSP_vsmul(mono, 1, &inv, &mono, 1, vDSP_Length(n))
        }

        // Silence detection
        var peak: Float = 0
        vDSP_maxmgv(mono, 1, &peak, vDSP_Length(n))
        if peak < AudioEngine.SILENT_PEAK_THRESHOLD { silentBufferCount += 1 }
        else                                         { silentBufferCount = 0 }
        let silent = silentBufferCount >= AudioEngine.SILENT_BUFFERS_FOR_HINT

        lock.lock()
        ensureCapacity_locked(writePos_ + n)
        let dst = tapeBuffer.advanced(by: writePos_)
        mono.withUnsafeBufferPointer { src in
            dst.update(from: src.baseAddress!, count: n)
        }
        writePos_ += n
        if writePos_ > tapeLength_ { tapeLength_ = writePos_ }
        // Keep read head close to write head so playback after stop lands at the right spot
        readPos_ = Double(writePos_)
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.inputSilent != silent { self.inputSilent = silent }
        }
    }

    /// Must be called while holding `lock`.
    private func ensureCapacity_locked(_ need: Int) {
        guard need > tapeCapacity else { return }
        var newCap = tapeCapacity
        while newCap < need { newCap *= 2 }
        let newBuf = UnsafeMutablePointer<Float>.allocate(capacity: newCap)
        newBuf.initialize(repeating: 0, count: newCap)
        newBuf.update(from: tapeBuffer, count: tapeLength_)
        tapeBuffer.deallocate()
        tapeBuffer   = newBuf
        tapeCapacity = newCap
    }

    // MARK: – Waveform

    private func startPeakTimer() {
        peakTimer?.invalidate()
        refreshPeaksNow()
        peakTimer = Timer.scheduledTimer(withTimeInterval: 0.35,
                                         repeats: true) { [weak self] _ in
            self?.refreshPeaksNow()
        }
    }

    private func refreshPeaksNow() {
        lock.lock()
        let len = tapeLength_
        guard len > 0 else { lock.unlock(); return }
        var snap = [Float](repeating: 0, count: len)
        snap.withUnsafeMutableBufferPointer { dst in
            dst.baseAddress!.update(from: tapeBuffer, count: len)
        }
        lock.unlock()

        let bins = AudioEngine.WAVE_BINS
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let peaks = AudioEngine.computePeaks(snap, bins: bins)
            DispatchQueue.main.async { self?.waveformPeaks = peaks }
        }
    }

    static func computePeaks(_ tape: [Float], bins: Int) -> [Float] {
        guard tape.count >= 2 else { return [Float](repeating: 0, count: bins) }
        let binSize = max(1, tape.count / bins)
        var peaks   = [Float](repeating: 0, count: bins)
        tape.withUnsafeBufferPointer { ptr in
            for i in 0..<bins {
                let start = i * binSize
                let end   = min(start + binSize, tape.count)
                guard end > start else { break }
                vDSP_maxmgv(ptr.baseAddress! + start, 1, &peaks[i], vDSP_Length(end - start))
            }
        }
        return peaks
    }

    var positionRatio: Double {
        tapeLength > 0 ? Double(position) / Double(tapeLength) : 0
    }

    // MARK: – Input device selection (avoid BlackHole / virtual devices)

    private func applyPreferredInputDevice() {
        guard let id = AudioEngine.preferredInputDeviceID() else {
            NSLog("DigitalTape: no real input device found — using system default")
            return
        }
        guard let inputAU = avEngine.inputNode.audioUnit else {
            NSLog("DigitalTape: input audio unit unavailable")
            return
        }
        var dev = id
        let status = AudioUnitSetProperty(
            inputAU,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &dev,
            UInt32(MemoryLayout<AudioDeviceID>.size))
        if status != noErr {
            NSLog("DigitalTape: AudioUnitSetProperty(CurrentDevice) failed: \(status)")
        } else {
            NSLog("DigitalTape: input device set to id=\(id) (\(AudioEngine.deviceName(id) ?? "?"))")
        }
    }

    private static func preferredInputDeviceID() -> AudioDeviceID? {
        if let def = systemDefaultInputDeviceID(), isUsableInputDevice(def) {
            return def
        }
        for id in allDeviceIDs() where isUsableInputDevice(id) {
            return id
        }
        return nil
    }

    private static func systemDefaultInputDeviceID() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr, 0, nil, &size, &id)
        return status == noErr && id != 0 ? id : nil
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
                AudioObjectID(kAudioObjectSystemObject),
                &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func isUsableInputDevice(_ id: AudioDeviceID) -> Bool {
        guard id != 0 else { return false }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope:    kAudioDevicePropertyScopeInput,
            mElement:  kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr,
              size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, listPtr) == noErr else { return false }
        let bl = UnsafeMutableAudioBufferListPointer(listPtr)
        var totalChannels: UInt32 = 0
        for b in bl { totalChannels += b.mNumberChannels }
        guard totalChannels > 0 else { return false }

        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(id, &addr, 0, nil, &tSize, &transport) == noErr {
            if transport == kAudioDeviceTransportTypeVirtual ||
               transport == kAudioDeviceTransportTypeAggregate {
                return false
            }
        }

        if let name = deviceName(id)?.lowercased() {
            let blocked = ["blackhole", "loopback", "soundflower", "aggregate", "ndi", "vb-cable"]
            for term in blocked where name.contains(term) { return false }
        }
        return true
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope:    kAudioObjectPropertyScopeGlobal,
            mElement:  kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name)
        guard status == noErr, let cf = name?.takeRetainedValue() else { return nil }
        return cf as String
    }
}
