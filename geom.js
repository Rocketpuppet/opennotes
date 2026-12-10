// Distance from point (px,py) to segment (ax,ay)-(bx,by).
export function distToSeg(px, py, ax, ay, bx, by) {
  const dx = bx - ax, dy = by - ay;
  const len2 = dx * dx + dy * dy;
  const t = len2 ? Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / len2)) : 0;
  return Math.hypot(px - (ax + t * dx), py - (ay + t * dy));
}

// Does an eraser of radius r at (x,y) touch this stroke?
export function strokeHit(stroke, x, y, r) {
  const p = stroke.points, reach = r + stroke.width / 2;
  if (p.length === 1) return Math.hypot(p[0][0] - x, p[0][1] - y) <= reach;
  for (let i = 1; i < p.length; i++) {
    if (distToSeg(x, y, p[i - 1][0], p[i - 1][1], p[i][0], p[i][1]) <= reach) return true;
  }
  return false;
}

// Strokes are drawn as quadratic curves through segment midpoints: smooth corners, no added lag.
// Curve segment i (1..n-2) runs from segStart to the midpoint after point i, with point i as control.
const mid = (c, d) => [(c[0] + d[0]) / 2, (c[1] + d[1]) / 2, (c[2] + d[2]) / 2];
export const segStart = (p, i) => i === 1 ? p[0] : mid(p[i - 1], p[i]);
// Where the still-changing end of a stroke begins: the end of its last finished segment.
export const tailStart = p => p.length < 3 ? p[0] : mid(p[p.length - 2], p[p.length - 1]);

// Dense samples [x, y, pressure] along segment i, excluding its start point.
export function segment(p, i, step = 1.5) {
  const a = segStart(p, i), c = p[i], b = mid(c, p[i + 1]), out = [];
  const len = Math.hypot(c[0] - a[0], c[1] - a[1]) + Math.hypot(b[0] - c[0], b[1] - c[1]);
  const k = Math.max(1, Math.ceil(len / step));
  for (let j = 1; j <= k; j++) {
    const t = j / k, u = 1 - t, w0 = u * u, w1 = 2 * u * t, w2 = t * t;
    out.push([w0 * a[0] + w1 * c[0] + w2 * b[0], w0 * a[1] + w1 * c[1] + w2 * b[1], w0 * a[2] + w1 * c[2] + w2 * b[2]]);
  }
  return out;
}

// The whole stroke as dense samples: first point, every segment, last point.
export function smooth(points, step = 1.5) {
  const n = points.length;
  if (n < 3) return points.slice();
  const out = [points[0]];
  for (let i = 1; i < n - 1; i++) out.push(...segment(points, i, step));
  out.push(points[n - 1]);
  return out;
}
