import AppKit
import SwiftUI

/// Draws the Everview logo (a sun on a horizon) and its "sunrise" activity animation.
///
/// The menu bar icon and the popover header both use this, so they always look and move the same.
/// Coordinates are the logo SVG's own units: the horizon is the line y = 31 from x 12 to 36,
/// the sun is the top half of a circle centred at (24, 31) with radius 7, plus three short rays.
enum SunriseGlyph {
    /// One full set-and-rise takes this long, in seconds.
    static let period: TimeInterval = 2.0

    /// The part of the logo to fit into the drawing area.
    static let menuBarViewBox = CGRect(x: 10, y: 10.75, width: 28, height: 28) // cropped tight
    static let markViewBox = CGRect(x: 8, y: 8.75, width: 32, height: 32)      // matches everview-mark.svg

    /// How far the sun has set at a moment in time: 0 = fully up, 1 = hidden below the horizon.
    /// It's based on the clock (not on when an animation started), so every copy of the icon moves in sync.
    static func sink(at date: Date) -> CGFloat {
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        return (1 - cos(2 * .pi * phase)) / 2 // eases in and out
    }

    /// Seconds until the current loop ends with the sun fully up again.
    static func timeToLoopEnd(from date: Date = Date()) -> TimeInterval {
        period - date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
    }

    /// Draws the logo into `rect` of a context whose y axis points down.
    /// - Parameters:
    ///   - sink: 0…1, see `sink(at:)`.
    ///   - reduceMotion: when the user asked macOS to reduce motion, the sun stays put and only the rays fade.
    static func draw(
        in context: CGContext,
        rect: CGRect,
        viewBox: CGRect,
        sink: CGFloat,
        sunColor: CGColor,
        lineColor: CGColor,
        lineWidth: CGFloat,
        reduceMotion: Bool = false
    ) {
        let horizon: CGFloat = 31
        let drop = reduceMotion ? 0 : sink * 8          // the sun's radius is 7, so 8 hides it completely
        let rayAlpha = reduceMotion ? 1 - 0.7 * sink : 1 - sink

        context.saveGState()
        // Map the view box onto the rect, keeping proportions and centring it.
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        context.translateBy(x: rect.midX - viewBox.midX * scale, y: rect.midY - viewBox.midY * scale)
        context.scaleBy(x: scale, y: scale)
        context.setLineCap(.round)
        context.setLineWidth(lineWidth)

        // Sun and rays: only the part above the horizon is visible.
        context.saveGState()
        context.clip(to: CGRect(x: viewBox.minX, y: viewBox.minY,
                                width: viewBox.width, height: horizon - viewBox.minY))

        let sun = CGMutablePath()
        sun.addArc(center: CGPoint(x: 24, y: horizon + drop), radius: 7,
                   startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
        sun.closeSubpath()
        context.addPath(sun)
        context.setFillColor(sunColor)
        context.fillPath()

        let rays: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 24, y: 21), CGPoint(x: 24, y: 18.5)),
            (CGPoint(x: 31.07, y: 23.93), CGPoint(x: 32.84, y: 22.16)),
            (CGPoint(x: 16.93, y: 23.93), CGPoint(x: 15.16, y: 22.16)),
        ]
        context.setAlpha(rayAlpha)
        for (start, end) in rays {
            context.move(to: CGPoint(x: start.x, y: start.y + drop))
            context.addLine(to: CGPoint(x: end.x, y: end.y + drop))
        }
        context.setStrokeColor(lineColor)
        context.strokePath()
        context.restoreGState()

        // The horizon never moves.
        context.move(to: CGPoint(x: 12, y: horizon))
        context.addLine(to: CGPoint(x: 36, y: horizon))
        context.setStrokeColor(lineColor)
        context.strokePath()

        context.restoreGState()
    }
}

/// The small logo in the popover header. While `animating`, the sun sets and rises;
/// when work stops it finishes the current loop so the sun never freezes half-set.
struct SunriseMark: View {
    var animating: Bool
    var size: CGFloat = 18

    @State private var running = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: !running)) { timeline in
            Canvas { context, canvasSize in
                let sink = running ? SunriseGlyph.sink(at: timeline.date) : 0
                context.withCGContext { cg in
                    SunriseGlyph.draw(
                        in: cg,
                        rect: CGRect(origin: .zero, size: canvasSize),
                        viewBox: SunriseGlyph.markViewBox,
                        sink: sink,
                        sunColor: NSColor(Color.evTan).cgColor,
                        lineColor: NSColor(Color.evAccent).cgColor,
                        lineWidth: 2.3,
                        reduceMotion: reduceMotion
                    )
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(animating ? "Everview, working" : "Everview")
        .task(id: animating) {
            if animating {
                running = true
            } else if running {
                // Let the sun come back up before stopping. Cancelled if work starts again meanwhile.
                try? await Task.sleep(for: .seconds(SunriseGlyph.timeToLoopEnd()))
                if !Task.isCancelled { running = false }
            }
        }
    }
}
