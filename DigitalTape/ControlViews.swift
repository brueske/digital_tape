import SwiftUI

// MARK: – OLED Display

struct OLEDDisplay: View {
    let seconds: Double
    let index:   Int

    private var timeString: String {
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        let f = Int(seconds.truncatingRemainder(dividingBy: 1) * 100)
        return String(format: "%d.%02d.%02d", m, s, f)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("TODAY")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color(white: 0.92))
                Spacer()
                Text(String(format: "%02d", index))
                    .font(.system(size: 7, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.black)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 2)
                    .background(Color(white: 0.86))
                    .clipShape(RoundedRectangle(cornerRadius: 2))
            }
            Text(timeString)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(Color(white: 0.72))
        }
        .padding(7)
        .frame(width: 136, height: 48)
        .background(Color(white: 0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(Color(white: 0.20), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: – Record indicator dot

struct RecordDot: View {
    let active: Bool
    @State private var visible = true

    var body: some View {
        Circle()
            .fill(active && visible ? Color(red: 0.85, green: 0.18, blue: 0.18) : Color(white: 0.22))
            .frame(width: 8, height: 8)
            .onReceive(
                Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
            ) { _ in
                if active { visible.toggle() } else { visible = true }
            }
    }
}

// MARK: – Side shoulder buttons (rewind / fast-forward)

struct SideButton: View {
    enum Direction { case up, down }
    let direction: Direction
    let onPress:   () -> Void
    let onRelease: () -> Void

    @State private var pressed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color(white: pressed ? 0.12 : 0.18))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color(white: 0.26), lineWidth: 0.5)
                )
            Image(systemName: "triangle.fill")
                .rotationEffect(direction == .down ? .degrees(180) : .zero)
                .font(.system(size: 7, weight: .black))
                .foregroundStyle(Color(white: 0.60))
        }
        .frame(width: 22, height: 44)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    onPress()
                }
                .onEnded { _ in
                    pressed = false
                    onRelease()
                }
        )
    }
}

// MARK: – Transport button

struct TransportButton: View {
    enum Kind { case record, play, stop, eject }
    let kind:   Kind
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(white: 0.155))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color(white: 0.26), lineWidth: 0.5)
                    )
                iconView
            }
            .frame(width: 58, height: 58)
        }
        .buttonStyle(TapeButtonStyle())
    }

    @ViewBuilder
    private var iconView: some View {
        switch kind {
        case .record:
            Circle()
                .fill(Color(red: 0.85, green: 0.18, blue: 0.18))
                .frame(width: 20, height: 20)
        case .play:
            Image(systemName: "play.fill")
                .font(.system(size: 17))
                .foregroundStyle(Color(white: 0.84))
                .offset(x: 2)
        case .stop:
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color(white: 0.84))
                .frame(width: 18, height: 18)
        case .eject:
            Image(systemName: "eject.fill")
                .font(.system(size: 15))
                .foregroundStyle(Color(white: 0.84))
        }
    }
}

private struct TapeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeInOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: – Transport bar

struct TransportBar: View {
    let onRecord: () -> Void
    let onPlay:   () -> Void
    let onStop:   () -> Void
    let onEject:  () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Spacer()
            TransportButton(kind: .record, action: onRecord)
            TransportButton(kind: .play,   action: onPlay)
            TransportButton(kind: .stop,   action: onStop)
            TransportButton(kind: .eject,  action: onEject)
            Spacer()
        }
        .frame(height: 86)
        .background(Color(white: 0.09))
        .overlay(alignment: .top) {
            Divider().background(Color(white: 0.18))
        }
    }
}
