// Self-check for Stabilizer.swift. CI runs:
//   swiftc OpenNotes/Stabilizer.swift Tests/main.swift -o stabtest && ./stabtest
import CoreGraphics
import Foundation

func check(_ ok: Bool, _ what: String) {
    if !ok { print("FAIL: \(what)"); exit(1) }
}

// A shaky horizontal line becomes straight, keeping endpoints and point count.
let shaky = (0...40).map { i in CGPoint(x: CGFloat(i) * 5, y: 100 + (i % 2 == 0 ? 1.8 : -1.8)) }
let line = Stabilizer.process(shaky, strength: 1)
check(line.count == shaky.count, "line keeps point count")
check(line.first == shaky.first && line.last == shaky.last, "line keeps endpoints")
check(line.allSatisfy { abs($0.y - shaky[0].y) < 0.001 }, "line points lie on the endpoint line") // both ends at the same height

// A curve (half circle) is not straightened, but its jitter is reduced.
let curve = (0...60).map { i -> CGPoint in
    let t = Double(i) / 60 * .pi
    return CGPoint(x: 100 + 80 * cos(t) + (i % 2 == 0 ? 1.5 : -1.5), y: 100 + 80 * sin(t))
}
check(Stabilizer.straightened(curve, strength: 2) == nil, "curve is not straightened")
let smooth = Stabilizer.process(curve, strength: 2)
func jitter(_ p: [CGPoint]) -> CGFloat {
    (1..<(p.count - 1)).reduce(0) { s, i in s + hypot(p[i - 1].x - 2 * p[i].x + p[i + 1].x, p[i - 1].y - 2 * p[i].y + p[i + 1].y) }
}
check(jitter(smooth) < jitter(curve) * 0.3, "smoothing cuts jitter")
check(smooth.first == curve.first && smooth.last == curve.last, "smoothing keeps endpoints")

// Off, short strokes and tiny strokes pass through untouched.
check(Stabilizer.process(curve, strength: 0) == curve, "strength 0 is a no-op")
let tick = [CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 1), CGPoint(x: 10, y: 0)]
check(Stabilizer.straightened(tick, strength: 2) == nil, "short ticks are not straightened")
check(Stabilizer.process([CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 2)], strength: 2).count == 2, "two-point stroke untouched")
print("stabilizer ok")
