// Run: node test.mjs
import assert from 'node:assert/strict';
import { distToSeg, strokeHit } from './geom.js';

assert.equal(distToSeg(5, 3, 0, 0, 10, 0), 3);       // above the middle
assert.equal(distToSeg(-4, 3, 0, 0, 10, 0), 5);      // past an end -> distance to endpoint
assert.equal(distToSeg(3, 4, 0, 0, 0, 0), 5);        // zero-length segment
const s = { width: 4, points: [[0, 0, .5], [100, 0, .5]] };
assert.ok(strokeHit(s, 50, 7, 5));                   // 7 <= 5 + 2
assert.ok(!strokeHit(s, 50, 8, 5));
assert.ok(strokeHit({ width: 2, points: [[10, 10, .5]] }, 12, 10, 1)); // a dot
console.log('ok');
