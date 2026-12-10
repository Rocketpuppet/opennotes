// Run: node test.mjs
import assert from 'node:assert/strict';
import { distToSeg, strokeHit, smooth } from './geom.js';

assert.equal(distToSeg(5, 3, 0, 0, 10, 0), 3);       // above the middle
assert.equal(distToSeg(-4, 3, 0, 0, 10, 0), 5);      // past an end -> distance to endpoint
assert.equal(distToSeg(3, 4, 0, 0, 0, 0), 5);        // zero-length segment
const s = { width: 4, points: [[0, 0, .5], [100, 0, .5]] };
assert.ok(strokeHit(s, 50, 7, 5));                   // 7 <= 5 + 2
assert.ok(!strokeHit(s, 50, 8, 5));
assert.ok(strokeHit({ width: 2, points: [[10, 10, .5]] }, 12, 10, 1)); // a dot

// smooth: keeps both ends, dense samples, never steps far, stays inside the input's box
const raw = [[0, 0, 0], [30, 0, .5], [30, 30, 1], [60, 30, .5]];
const sm = smooth(raw);
assert.deepEqual(sm[0], raw[0]);
assert.deepEqual(sm.at(-1), raw.at(-1));
for (let i = 1; i < sm.length; i++) assert.ok(Math.hypot(sm[i][0] - sm[i - 1][0], sm[i][1] - sm[i - 1][1]) <= 21.3);
assert.ok(sm.every(p => p[0] >= 0 && p[0] <= 60 && p[1] >= 0 && p[1] <= 30 && p[2] >= 0 && p[2] <= 1));
assert.ok(sm.length > 40);
assert.equal(smooth([[1, 2, .5]]).length, 1);

console.log('ok');
// segments stitch together: each starts exactly where the previous ended
import { segment, segStart, tailStart } from './geom.js';
for (let i = 2; i < raw.length - 1; i++) assert.deepEqual(segStart(raw, i), segment(raw, i - 1).at(-1));
assert.deepEqual(tailStart(raw), segment(raw, raw.length - 2).at(-1));
assert.deepEqual(tailStart([[1, 1, 1], [2, 2, 1]]), [1, 1, 1]);
console.log('ok segments');
