/**
 * Wake-up planning: the Shinkansleep core. wake = departure - platform buffer - first mile - prep.
 */
import { minutesToStation } from './places.js';

/**
 * @typedef {import('./timetable.js').Train} Train
 * @typedef {import('./places.js').Place} Place
 * @typedef {{ wakeMin: number, leaveMin: number, firstMileMin: number, platformByMin: number }} WakePlan
 */

/** First mile when the home is not near the boarding station: +15 min transfer penalty (MODEL). */
const OTHER_STATION_PENALTY = 15;

/**
 * @param {{ train: Train, home?: Place|null, prepMin?: number, bufferMin?: number }} args
 * @returns {WakePlan}
 */
export function wakePlan({ train, home = null, prepMin = 35, bufferMin = 10 }) {
  let firstMileMin = 0;
  if (home) {
    firstMileMin = minutesToStation(home, train.fromId) ?? home.minutes + OTHER_STATION_PENALTY;
  }
  const platformByMin = train.depMin - bufferMin;
  const leaveMin = platformByMin - firstMileMin;
  return { wakeMin: leaveMin - prepMin, leaveMin, firstMileMin, platformByMin };
}

/**
 * Extra minutes of sleep plan B gives over plan A (negative = B wakes you earlier).
 * @param {WakePlan} planA
 * @param {WakePlan} planB
 */
export function sleepGain(planA, planB) {
  return planB.wakeMin - planA.wakeMin;
}
