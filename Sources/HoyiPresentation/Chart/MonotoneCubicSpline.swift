import Foundation

/// 2D point in screen or data coordinates for monotone cubic spline interpolation.
public struct MonotoneCubicPoint: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Single cubic Bezier span produced by Fritsch–Carlson monotone Hermite interpolation.
/// Endpoints match input samples exactly, and `evaluate(at:)` is strictly monotone on `[0, 1]`
/// with zero overshoot or invented extrema.
public struct MonotoneCubicSegment: Equatable, Sendable {
    public let start: MonotoneCubicPoint
    public let control1: MonotoneCubicPoint
    public let control2: MonotoneCubicPoint
    public let end: MonotoneCubicPoint

    public init(
        start: MonotoneCubicPoint,
        control1: MonotoneCubicPoint,
        control2: MonotoneCubicPoint,
        end: MonotoneCubicPoint
    ) {
        self.start = start
        self.control1 = control1
        self.control2 = control2
        self.end = end
    }

    /// Evaluates the cubic Bezier curve at parameter `t` in `[0, 1]`.
    public func evaluate(at t: Double) -> MonotoneCubicPoint {
        let clamped = min(max(t, 0.0), 1.0)
        let u = 1.0 - clamped
        let uu = u * u
        let tt = clamped * clamped
        let uuu = uu * u
        let ttt = tt * clamped
        let c1Weight = 3.0 * uu * clamped
        let c2Weight = 3.0 * u * tt

        let x = uuu * start.x + c1Weight * control1.x + c2Weight * control2.x + ttt * end.x
        let y = uuu * start.y + c1Weight * control1.y + c2Weight * control2.y + ttt * end.y
        return MonotoneCubicPoint(x: x, y: y)
    }
}

/// Fritsch–Carlson limited Monotone Cubic Hermite spline generator for visual chart rendering.
///
/// Rendering-only geometry helper: callers MUST split missing-sample gaps BEFORE calling
/// `cubics(...)` so zero interpolation ever crosses missing telemetry spans.
public enum MonotoneCubicSpline {
    /// Computes C¹-continuous monotone cubic Bezier segments for an evidence-contiguous point series.
    /// - Filters non-finite values and deduplicates equal/non-increasing X values safely (zero division by zero).
    /// - Guarantees exact endpoints, flat plateaus stay flat, and no overshoot beyond `[min(y0, y1), max(y0, y1)]`.
    public static func cubics(points: [MonotoneCubicPoint]) -> [MonotoneCubicSegment] {
        var cleaned: [MonotoneCubicPoint] = []
        cleaned.reserveCapacity(points.count)
        for pt in points {
            guard pt.x.isFinite, pt.y.isFinite else { continue }
            if let last = cleaned.last {
                if pt.x > last.x {
                    cleaned.append(pt)
                } else if pt.x == last.x {
                    // Replace duplicate timestamp with latest value to avoid zero dx.
                    cleaned[cleaned.count - 1] = pt
                }
                // Skip strictly out-of-order points to preserve monotonic X.
            } else {
                cleaned.append(pt)
            }
        }

        let count = cleaned.count
        guard count >= 2 else { return [] }

        var slopes = [Double](repeating: 0.0, count: count - 1)
        for i in 0..<(count - 1) {
            let dx = cleaned[i + 1].x - cleaned[i].x
            let rawSlope = (cleaned[i + 1].y - cleaned[i].y) / dx
            slopes[i] = rawSlope.isFinite ? rawSlope : 0.0
        }

        var tangents = [Double](repeating: 0.0, count: count)
        tangents[0] = slopes[0]
        tangents[count - 1] = slopes[count - 2]
        if count > 2 {
            for i in 1..<(count - 1) {
                if slopes[i - 1] * slopes[i] <= 0.0 {
                    tangents[i] = 0.0
                } else {
                    tangents[i] = (slopes[i - 1] + slopes[i]) * 0.5
                }
            }
        }

        // Fritsch–Carlson monotonicity constraint (radius <= 3 preserves monotonicity on every span).
        for i in 0..<(count - 1) {
            let slope = slopes[i]
            guard slope.isFinite, slope != 0.0 else {
                tangents[i] = 0.0
                tangents[i + 1] = 0.0
                continue
            }
            let a = tangents[i] / slope
            let b = tangents[i + 1] / slope
            let radius = hypot(a, b)
            if !radius.isFinite {
                tangents[i] = 0.0
                tangents[i + 1] = 0.0
            } else if radius > 3.0 {
                let scale = 3.0 / radius
                tangents[i] = scale * a * slope
                tangents[i + 1] = scale * b * slope
            }
        }

        var segments: [MonotoneCubicSegment] = []
        segments.reserveCapacity(count - 1)
        for i in 0..<(count - 1) {
            let p0 = cleaned[i]
            let p1 = cleaned[i + 1]
            let third = (p1.x - p0.x) / 3.0
            let c1 = MonotoneCubicPoint(x: p0.x + third, y: p0.y + third * tangents[i])
            let c2 = MonotoneCubicPoint(x: p1.x - third, y: p1.y - third * tangents[i + 1])
            segments.append(MonotoneCubicSegment(start: p0, control1: c1, control2: c2, end: p1))
        }
        return segments
    }

    /// Tuple convenience overload matching `(x: Double, y: Double)` series inputs.
    public static func cubics(points: [(x: Double, y: Double)]) -> [MonotoneCubicSegment] {
        cubics(points: points.map { MonotoneCubicPoint(x: $0.x, y: $0.y) })
    }
}
