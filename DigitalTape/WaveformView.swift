import SwiftUI

struct WaveformView: View {
    let peaks:         [Float]
    let positionRatio: Double
    var onSeek: ((Double) -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                drawWaveform(ctx: ctx, size: size)
            }
            .background(Color(white: 0.065))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { val in
                        let ratio = (val.location.x / geo.size.width).clamped(to: 0...1)
                        onSeek?(ratio)
                    }
            )
        }
    }

    private func drawWaveform(ctx: GraphicsContext, size: CGSize) {
        guard !peaks.isEmpty else { return }

        let mid   = size.height / 2
        let n     = peaks.count
        let barW  = size.width / CGFloat(n)
        let curX  = CGFloat(positionRatio) * size.width

        // Bars
        for (i, peak) in peaks.enumerated() {
            let x  = CGFloat(i) * barW
            let bh = max(1.0, CGFloat(peak) * (size.height - 10))
            let played = x < curX

            let bar = Path(CGRect(x: x, y: mid - bh / 2, width: max(1, barW - 1), height: bh))

            if played {
                ctx.fill(bar, with: .color(Color(white: 0.82, opacity: 0.9)))
            } else {
                ctx.fill(bar, with: .color(Color(white: 0.38, opacity: 0.55)))
            }
        }

        // Playhead line
        var head = Path()
        head.move(to:    CGPoint(x: curX, y: 0))
        head.addLine(to: CGPoint(x: curX, y: size.height))
        ctx.stroke(head, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
    }
}

// MARK: – Comparable clamp helper
private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
