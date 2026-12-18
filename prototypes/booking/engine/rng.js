/**
 * Deterministic seeded RNG: the engine never calls Math.random. Same seed string -> same sequence.
 */

/**
 * 32-bit FNV-1a hash of a string.
 * @param {string} s
 * @returns {number}
 */
export function hashString(s) {
  let h = 0x811c9dc5;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 0x01000193);
  }
  return h >>> 0;
}

/**
 * mulberry32 PRNG seeded from a string hash. Returns floats in [0, 1).
 * @param {string|number} seedString
 * @returns {() => number}
 */
export function seeded(seedString) {
  let a = hashString(String(seedString));
  return function next() {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/**
 * One deterministic float in [0,1) for a key (handy for per-item draws without keeping state).
 * @param {string} key
 */
export function unit(key) {
  return seeded(key)();
}
