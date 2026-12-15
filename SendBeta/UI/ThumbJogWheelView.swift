import SwiftUI
import UIKit

struct JogMarker: Identifiable {
    let id: String
    let timeMs: Int
    let color: Color
}

/// Horizontal rotary/tick scrubbing wheel with UIImpactFeedbackGenerator ticks every 5 frames.
struct ThumbJogWheelView: View {
    @Binding var positionMs: Double
    let durationMs: Int
    let markers: [JogMarker]
    var onScrubStateChanged: (Bool) -> Void
    var onSeek: (Double) -> Void

    @State private var dragStartMs: Double = 0
    @State private var lastTickBucket: Int = 0
    @State private var isDragging = false

    private let haptic = UIImpactFeedbackGenerator(style: .light)

    var body: some View {
        VStack(spacing: 8) {
            // Timeline overview with color-coded coaching dots (Amber = tip, Green = strong, Coral = fall)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2)).frame(height: 4)
                    let frac = min(max(positionMs / Double(max(durationMs, 1)), 0), 1)
                    Capsule().fill(Color.lime).frame(width: geo.size.width * frac, height: 4)
                    ForEach(markers) { m in
                        let mx = CGFloat(Double(m.timeMs) / Double(max(durationMs, 1))) * geo.size.width
                        Circle()
                            .fill(m.color)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.ink, lineWidth: 1.5))
                            .position(x: min(max(mx, 6), geo.size.width - 6), y: 10)
                            .onTapGesture { onSeek(Double(m.timeMs)) }
                    }
                }
            }
            .frame(height: 20)

            // Rotary Tick Wheel (drag slowly = frame-by-frame; flick = faster scrub)
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(0.65))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(isDragging ? Color.lime : Color.white.opacity(0.2), lineWidth: 1)
                    )
                HStack(spacing: 9) {
                    ForEach(0..<42, id: \.self) { idx in
                        Capsule()
                            .fill(Color.white.opacity(idx % 5 == 0 ? 0.65 : 0.25))
                            .frame(width: 2, height: idx % 5 == 0 ? 22 : 11)
                    }
                }
                .offset(x: -CGFloat((positionMs / 15.0).truncatingRemainder(dividingBy: 11)))
                .clipped()

                // Fixed center playhead needle
                Capsule()
                    .fill(Color.lime)
                    .frame(width: 3, height: 32)
                    .shadow(color: Color.lime.opacity(0.75), radius: 5)
            }
            .frame(height: 48)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            dragStartMs = positionMs
                            haptic.prepare()
                            onScrubStateChanged(true)
                        }
                        let dx = Double(value.translation.width)
                        let speedMultiplier = abs(dx) > 120 ? 1.6 : 1.0
                        let deltaMs = (-dx * 15.0) * speedMultiplier
                        let next = min(Double(max(durationMs, 1)), max(0, dragStartMs + deltaMs))

                        // Haptic tick every 5 frames (~166ms at 30fps)
                        let bucket = Int((next / 33.3) / 5.0)
                        if bucket != lastTickBucket {
                            lastTickBucket = bucket
                            haptic.impactOccurred()
                        }
                        onSeek(next)
                    }
                    .onEnded { _ in
                        isDragging = false
                        onScrubStateChanged(false)
                    }
            )
        }
    }
}
