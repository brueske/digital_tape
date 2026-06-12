import SwiftUI

struct DiskView: View {
    @Binding var angle: Double          // degrees
    var onPress:   () -> Void
    var onSpin:    (Double) -> Void     // degrees per second (signed: + forward, − reverse)
    var onRelease: () -> Void

    @State private var prevAngleRad: Double? = nil
    @State private var lastEventTime: Date?  = nil
    @State private var dragging              = false

    // Polls while the user is touching the disk — if no drag event has
    // arrived for a moment, we infer the disk is being held still and
    // emit a 0-velocity spin so the audio stops.
    private let stillnessProbe = Timer.publish(every: 0.04,
                                               on: .main,
                                               in: .common).autoconnect()

    var body: some View {
        GeometryReader { geo in
            let side   = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)

            DiskCanvas(angle: angle, size: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { val in
                            let now = Date()
                            let a = atan2(val.location.y - center.y,
                                         val.location.x - center.x)  // radians

                            if !dragging {
                                dragging = true
                                onPress()
                                onSpin(0)
                            } else if let prev = prevAngleRad,
                                      let prevTime = lastEventTime {
                                var delta = a - prev
                                if delta >  .pi { delta -= 2 * .pi }
                                if delta < -.pi { delta += 2 * .pi }
                                let dDeg = delta * (180 / .pi)
                                angle += dDeg
                                let dt = now.timeIntervalSince(prevTime)
                                if dt > 0 { onSpin(dDeg / dt) }
                            }

                            prevAngleRad  = a
                            lastEventTime = now
                        }
                        .onEnded { _ in
                            dragging      = false
                            prevAngleRad  = nil
                            lastEventTime = nil
                            onRelease()
                        }
                )
                .onReceive(stillnessProbe) { now in
                    // If we're being held but the cursor hasn't moved
                    // for ~80 ms, treat that as a stationary hold (rate 0).
                    if dragging,
                       let last = lastEventTime,
                       now.timeIntervalSince(last) > 0.08 {
                        onSpin(0)
                    }
                }
        }
    }
}

// MARK: – Canvas drawing

private struct DiskCanvas: View {
    let angle: Double   // degrees
    let size:  CGFloat

    var body: some View {
        Canvas { ctx, canvasSize in
            let cx = canvasSize.width  / 2
            let cy = canvasSize.height / 2
            let r  = (size / 2) - 10

            // ── Outer shadow ring ──────────────────────────────────────
            // (approximated with a slightly-larger dark circle)
            let shadowRect = CGRect(x: cx - r - 10, y: cy - r - 10,
                                    width: (r + 10) * 2, height: (r + 10) * 2)
            ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(0.35)))

            // ── Disk face ──────────────────────────────────────────────
            let diskRect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: diskRect),
                     with: .color(Color(white: 0.13)))
            ctx.stroke(Path(ellipseIn: diskRect),
                       with: .color(Color(white: 0.22)), lineWidth: 1.5)

            // ── Rotating groove lines ──────────────────────────────────
            let grooveShading: GraphicsContext.Shading = .color(Color(white: 0.24, opacity: 0.75))
            for baseDeg in stride(from: 0.0, to: 180.0, by: 45.0) {
                let rad = CGFloat((baseDeg + angle) * .pi / 180.0)
                var line = Path()
                line.move(to:    CGPoint(x: cx - r * cos(rad), y: cy - r * sin(rad)))
                line.addLine(to: CGPoint(x: cx + r * cos(rad), y: cy + r * sin(rad)))
                ctx.stroke(line, with: grooveShading, lineWidth: 0.9)
            }

            // ── Thin concentric ring (adds depth) ──────────────────────
            let rr = r * 0.64
            ctx.stroke(Path(ellipseIn: CGRect(x: cx - rr, y: cy - rr, width: rr * 2, height: rr * 2)),
                       with: .color(Color(white: 0.20, opacity: 0.5)), lineWidth: 0.5)

            // ── Hub body ───────────────────────────────────────────────
            let hr      = r * 0.21
            let hubRect = CGRect(x: cx - hr, y: cy - hr, width: hr * 2, height: hr * 2)
            ctx.fill(Path(ellipseIn: hubRect),   with: .color(Color(white: 0.10)))
            ctx.stroke(Path(ellipseIn: hubRect), with: .color(Color(white: 0.28)), lineWidth: 1.0)

            // ── Hub dots (rotate with disk) ────────────────────────────
            for baseDeg in [0.0, 120.0, 240.0] {
                let a  = CGFloat((baseDeg + angle) * .pi / 180.0)
                let dx = cos(a) * hr * 0.55
                let dy = sin(a) * hr * 0.55
                let dr: CGFloat = 2.5
                let dotRect = CGRect(x: cx + dx - dr, y: cy + dy - dr, width: dr * 2, height: dr * 2)
                ctx.fill(Path(ellipseIn:   dotRect), with: .color(Color(white: 0.08)))
                ctx.stroke(Path(ellipseIn: dotRect), with: .color(Color(white: 0.35)), lineWidth: 0.5)
            }
        }
    }
}
