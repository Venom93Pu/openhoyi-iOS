import HoyiPresentation
import Testing

@Suite("MonotoneCubicSpline Tests")
struct MonotoneCubicSplineTests {
    @Test("Irregularly spaced step/ramp stays strictly monotone with zero overshoot")
    func irregularSpacingStaysStrictlyMonotone() {
        let points: [(x: Double, y: Double)] = [
            (0.0, 0.0),
            (1.0, 2.0),
            (1.2, 8.9),
            (4.5, 9.0),
            (12.0, 9.0),
            (13.0, 6.2),
            (25.0, 2.5),
            (28.0, 0.0),
        ]
        let segments = MonotoneCubicSpline.cubics(points: points)
        #expect(segments.count == points.count - 1)

        for (index, seg) in segments.enumerated() {
            #expect(seg.start.x == points[index].x)
            #expect(seg.start.y == points[index].y)
            #expect(seg.end.x == points[index + 1].x)
            #expect(seg.end.y == points[index + 1].y)

            let low = min(seg.start.y, seg.end.y) - 1e-9
            let high = max(seg.start.y, seg.end.y) + 1e-9
            let ascending = seg.end.y >= seg.start.y

            var prevY = seg.start.y
            for step in 0...40 {
                let t = Double(step) / 40.0
                let sample = seg.evaluate(at: t)
                #expect(sample.y >= low && sample.y <= high, "Segment \(index) overshot at t=\(t): y=\(sample.y) outside [\(low), \(high)]")
                if ascending {
                    #expect(sample.y >= prevY - 1e-9)
                } else {
                    #expect(sample.y <= prevY + 1e-9)
                }
                prevY = sample.y
            }
        }
    }

    @Test("Flat plateau stays completely flat without dip or hump")
    func flatPlateauStaysFlat() {
        let points: [(x: Double, y: Double)] = [
            (0.0, 2.0),
            (5.0, 9.0),
            (15.0, 9.0),
            (25.0, 9.0),
            (30.0, 4.0),
        ]
        let segments = MonotoneCubicSpline.cubics(points: points)
        #expect(segments.count == 4)

        // Both flat plateau spans [5..15] and [15..25] must have exact y == 9.0 everywhere.
        for flatIndex in [1, 2] {
            let seg = segments[flatIndex]
            #expect(seg.control1.y == 9.0)
            #expect(seg.control2.y == 9.0)
            for step in 0...20 {
                let y = seg.evaluate(at: Double(step) / 20.0).y
                #expect(abs(y - 9.0) < 1e-12)
            }
        }
    }

    @Test("Two-point segment degrades cleanly to exact linear segment")
    func twoPointDegradesLinearly() {
        let segments = MonotoneCubicSpline.cubics(points: [(x: 2.0, y: 3.0), (x: 8.0, y: 9.0)])
        #expect(segments.count == 1)
        let seg = segments[0]
        #expect(abs(seg.control1.x - 4.0) < 1e-12)
        #expect(abs(seg.control1.y - 5.0) < 1e-12)
        #expect(abs(seg.control2.x - 6.0) < 1e-12)
        #expect(abs(seg.control2.y - 7.0) < 1e-12)

        for step in 0...10 {
            let t = Double(step) / 10.0
            let sample = seg.evaluate(at: t)
            #expect(abs(sample.y - (sample.x + 1.0)) < 1e-12)
        }
    }

    @Test("Duplicate X, non-increasing X, single point, and non-finite inputs never divide by zero")
    func handlesDegenerateInputsSafely() {
        #expect(MonotoneCubicSpline.cubics(points: [MonotoneCubicPoint]()).isEmpty)
        #expect(MonotoneCubicSpline.cubics(points: [(x: 1.0, y: 2.0)]).isEmpty)
        #expect(MonotoneCubicSpline.cubics(points: [(x: 1.0, y: 2.0), (x: 1.0, y: 5.0)]).isEmpty)

        let noisy: [(x: Double, y: Double)] = [
            (0.0, 1.0),
            (0.0, 2.0),      // duplicate X -> replaces prior at x=0
            (Double.nan, 5), // non-finite -> skipped
            (5.0, 8.0),
            (4.0, 9.0),      // out-of-order X -> skipped
            (10.0, 6.0),
        ]
        let segments = MonotoneCubicSpline.cubics(points: noisy)
        #expect(segments.count == 2)
        #expect(segments[0].start == MonotoneCubicPoint(x: 0.0, y: 2.0))
        #expect(segments[0].end == MonotoneCubicPoint(x: 5.0, y: 8.0))
        #expect(segments[1].end == MonotoneCubicPoint(x: 10.0, y: 6.0))
        for seg in segments {
            #expect(seg.control1.x.isFinite && seg.control1.y.isFinite)
            #expect(seg.control2.x.isFinite && seg.control2.y.isFinite)
        }
    }
}
