import SwiftUI
import AVFoundation

struct ContentView: View {

    @StateObject private var engine = AudioEngine()

    // View-only state
    @State private var diskAngle:    Double = 0      // degrees
    @State private var diskDragging  = false         // user is touching the disk
    @State private var tapeIndex     = 1
    @State private var lastTick      = Date()

    // 60 fps timer for disk animation
    private let ticker = Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {

            // ── Waveform ─────────────────────────────────────────────
            WaveformView(
                peaks:         engine.waveformPeaks,
                positionRatio: engine.positionRatio
            ) { ratio in
                seekToRatio(ratio)
            }
            .frame(height: 62)

            // ── Label bar ─────────────────────────────────────────────
            HStack(spacing: 0) {
                Text("TP-7")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(white: 0.38))
                    .padding(.leading, 14)
                Spacer()
                if engine.state == .recording && engine.inputSilent {
                    Text("NO INPUT")
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .tracking(1.2)
                        .foregroundStyle(Color(red: 0.95, green: 0.74, blue: 0.32))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color(red: 0.95, green: 0.74, blue: 0.32)
                                            .opacity(0.55), lineWidth: 0.5)
                        )
                        .padding(.trailing, 10)
                        .transition(.opacity)
                }
                RecordDot(active: engine.state == .recording)
                    .padding(.trailing, 14)
            }
            .frame(height: 22)
            .background(Color(white: 0.108))
            .animation(.easeInOut(duration: 0.15), value: engine.inputSilent)

            // ── Main body ─────────────────────────────────────────────
            HStack(alignment: .center, spacing: 0) {

                // Left shoulder buttons
                VStack(spacing: 8) {
                    Spacer()
                    SideButton(direction: .up) {
                        engine.setRewind(true)
                    } onRelease: {
                        engine.setRewind(false)
                    }
                    SideButton(direction: .down) {
                        engine.setFastForward(true)
                    } onRelease: {
                        engine.setFastForward(false)
                    }
                    Spacer()
                }
                .frame(width: 34)

                // Disk + OLED
                VStack(spacing: 6) {
                    // OLED — top right
                    HStack {
                        Spacer()
                        OLEDDisplay(
                            seconds: Double(engine.position) / max(1.0, engine.sampleRate),
                            index:   tapeIndex
                        )
                    }

                    // Disk
                    DiskView(
                        angle: $diskAngle,
                        onPress: {
                            diskDragging = true
                            engine.diskGrab()
                        },
                        onSpin: { degPerSec in
                            engine.diskSpin(degreesPerSecond: degPerSec)
                        },
                        onRelease: {
                            diskDragging = false
                            engine.diskRelease()
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.leading, 8)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.113))

            // ── Transport ─────────────────────────────────────────────
            TransportBar(
                onRecord: { engine.record() },
                onPlay:   { engine.play() },
                onStop:   { engine.stop() },
                onEject:  { ejectAndNew() }
            )
        }
        .frame(width: 480)
        .background(Color(white: 0.11))
        .onReceive(ticker)  { now in tick(now: now) }
        .onAppear          { requestMicAndStart() }
    }

    // MARK: – Actions

    private func seekToRatio(_ ratio: Double) {
        let sample = Int(ratio * Double(engine.tapeLength))
        engine.seek(to: sample)
    }

    private func ejectAndNew() {
        tapeIndex += 1
        engine.newTape()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            engine.record()
        }
    }

    // MARK: – Disk tick (60 fps)
    //
    // While the user isn't dragging the disk, its visual rotation tracks the
    // current playback rate. The gesture takes over the angle while held.

    private func tick(now: Date) {
        let dt = now.timeIntervalSince(lastTick)
        lastTick = now

        guard !diskDragging else { return }

        let samplesPerSec = engine.displayRate * engine.sampleRate
        let revPerSec     = samplesPerSec / Double(SPR)
        let degPerSec     = revPerSec * 360.0
        diskAngle += degPerSec * dt

        diskAngle = diskAngle.truncatingRemainder(dividingBy: 360)
        if diskAngle < 0 { diskAngle += 360 }
    }

    // MARK: – Mic permission

    private func requestMicAndStart() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        NSLog("DigitalTape: mic authorizationStatus = \(status.rawValue)")
        switch status {
        case .authorized:
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                engine.record()
            }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                NSLog("DigitalTape: requestAccess granted = \(granted)")
                if granted {
                    DispatchQueue.main.async {
                        engine.record()
                    }
                }
            }
        case .denied:
            NSLog("DigitalTape: mic permission DENIED — enable it in System Settings → Privacy & Security → Microphone")
        case .restricted:
            NSLog("DigitalTape: mic permission restricted")
        @unknown default:
            NSLog("DigitalTape: mic permission unknown status")
        }
    }
}
