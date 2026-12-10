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
