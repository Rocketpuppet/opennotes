import CoreGraphics

/// Cleans up a finished stroke's points: a shaky stroke that is nearly straight becomes a
/// straight line; anything else is smoothed so hand tremor disappears but the shape stays.
/// Strength: 0 off, 1 light, 2 strong. Endpoints and point count never change.
enum Stabilizer {
    static func process(_ pts: [CGPoint], strength: Int) -> [CGPoint] {
        guard strength > 0, pts.count > 2 else { return pts }
        return straightened(pts, strength: strength) ?? smoothed(pts, radius: strength == 1 ? 1 : 3)
    }

    /// The points spread evenly along the line between the endpoints, if no point strays
    /// further from that line than a small share of its length (more allowed when strong).
    static func straightened(_ pts: [CGPoint], strength: Int) -> [CGPoint]? {
        guard let a = pts.first, let b = pts.last else { return nil }
        let len = hypot(b.x - a.x, b.y - a.y)
        guard len >= 25 else { return nil } // dots and short ticks are left alone
        let tolerance = max(1.5, len * (strength == 1 ? 0.035 : 0.06))
        let ux = (b.x - a.x) / len, uy = (b.y - a.y) / len
        for p in pts where abs((p.x - a.x) * uy - (p.y - a.y) * ux) > tolerance { return nil }
        // keep the stroke's own spacing (speed) along the line
        var along = [CGFloat](repeating: 0, count: pts.count)
        for i in 1..<pts.count { along[i] = along[i - 1] + hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y) }
        let total = along.last! > 0 ? along.last! : 1
        var out = along.map { d in CGPoint(x: a.x + (b.x - a.x) * d / total, y: a.y + (b.y - a.y) * d / total) }
        out[out.count - 1] = b // exact, whatever the rounding
        return out
    }

    /// Two passes of a moving average over interior points; endpoints stay fixed.
    static func smoothed(_ pts: [CGPoint], radius: Int) -> [CGPoint] {
        var cur = pts
        for _ in 0..<2 {
            var next = cur
            for i in 1..<(cur.count - 1) {
                let lo = max(0, i - radius), hi = min(cur.count - 1, i + radius)
                var x: CGFloat = 0, y: CGFloat = 0
                for j in lo...hi { x += cur[j].x; y += cur[j].y }
                let n = CGFloat(hi - lo + 1)
                next[i] = CGPoint(x: x / n, y: y / n)
            }
            cur = next
        }
        return cur
    }
}
