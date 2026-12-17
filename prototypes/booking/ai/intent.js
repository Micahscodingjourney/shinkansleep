// "Where to?" bar: free text or voice (English, Japanese, mixed) -> structured, editable TripRequest.
//
// Two parsers produce the same loose IntentDraft:
//   - the LLM (sampler.json, modelTier 'quick', few-shot bilingual prompt), and
//   - parseIntentFallback, a rule-based EN+JA parser that needs no model.
// resolveIntent is the deterministic gate both go through: names -> ids via the engine, relative
// dates and times resolved in code (never trusted from the model), defaults, sanity rules, issues and
// per-field confidence. understand() runs both and merges (rules fill what the model missed, and win
// whenever the model's value does not resolve).
//
// No globals, no Node APIs. The sampler is passed in (null = unavailable).

import * as engine from '../engine/index.js';

export const INTENT_PROMPT_VERSION = 'intent-v3';

const MIN_PER_DAY = 1440;
const MEETING_BUFFER_MIN = 15;

// ---------------------------------------------------------------------------------------------
// Schema

/** JSON schema of the loose model output. Names are as heard; dates/times are phrases or ISO/HH:MM. */
export const INTENT_SCHEMA = {
  type: 'object',
  additionalProperties: false,
  properties: {
    from: { type: ['string', 'null'], description: 'origin station or home area name as heard' },
    to: { type: ['string', 'null'], description: 'destination station or city as heard' },
    date: { type: ['string', 'null'], description: 'date phrase copied verbatim ("this Saturday", "明日", "Dec 24") or ISO if given' },
    depart_after: { type: ['string', 'null'], description: '"HH:MM" 24h or a phrase ("morning", "朝")' },
    depart_before: { type: ['string', 'null'] },
    arrive_by: { type: ['string', 'null'], description: '"HH:MM" 24h or phrase' },
    arrive_by_is_event: { type: ['boolean', 'null'], description: 'true if arrive_by is the start of a meeting/event (code adds a buffer)' },
    adults: { type: ['integer', 'null'] },
    children: { type: ['integer', 'null'] },
    seat_class: { enum: ['nonreserved', 'reserved', 'green', 'gran', null] },
    budget_yen: { type: ['integer', 'null'] },
    home: { type: ['string', 'null'], description: 'neighbourhood the user starts from (Shibuya, Shinjuku...)' },
    destination_place: { type: ['string', 'null'], description: 'sight/POI at the destination (Fushimi Inari...)' },
    prefs: {
      type: ['object', 'null'],
      properties: {
        fuji: { type: ['boolean', 'null'] }, window: { type: ['boolean', 'null'] }, aisle: { type: ['boolean', 'null'] },
        quiet: { type: ['boolean', 'null'] }, oversized: { type: ['boolean', 'null'] }, together: { type: ['boolean', 'null'] },
        near_exit: { type: ['boolean', 'null'] },
      },
    },
    priorities: {
      type: ['object', 'null'],
      properties: {
        price: { type: ['number', 'null'] }, sleep: { type: ['number', 'null'] }, speed: { type: ['number', 'null'] },
        comfort: { type: ['number', 'null'] }, reliability: { type: ['number', 'null'] },
      },
    },
    return: {
      type: ['object', 'null'],
      properties: { date: { type: ['string', 'null'] }, depart_after: { type: ['string', 'null'] }, arrive_by: { type: ['string', 'null'] } },
    },
    notes: { type: ['string', 'null'] },
  },
};

const DEFAULT_PRIORITIES = { price: 0.5, sleep: 0.5, speed: 0.5, comfort: 0.3, reliability: 0.5 };
const SEAT_CLASSES = ['nonreserved', 'reserved', 'green', 'gran'];

/** Light structural validator for model output. Returns cleaned draft or throws. */
export function validateDraft(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) throw new Error('draft: not an object');
  const str = (v) => (typeof v === 'string' && v.trim() ? v.trim().slice(0, 80) : null);
  const int = (v, lo, hi) => (Number.isInteger(v) && v >= lo && v <= hi ? v : v == null ? null : NaN);
  const d = {
    from: str(raw.from), to: str(raw.to), date: str(raw.date),
    depart_after: str(raw.depart_after), depart_before: str(raw.depart_before), arrive_by: str(raw.arrive_by),
    arrive_by_is_event: typeof raw.arrive_by_is_event === 'boolean' ? raw.arrive_by_is_event : null,
    adults: int(raw.adults, 0, 9), children: int(raw.children, 0, 9),
    seat_class: SEAT_CLASSES.includes(raw.seat_class) ? raw.seat_class : null,
    budget_yen: Number.isFinite(raw.budget_yen) && raw.budget_yen > 0 && raw.budget_yen < 1e6 ? Math.round(raw.budget_yen) : null,
    home: str(raw.home), destination_place: str(raw.destination_place),
    prefs: {}, priorities: {}, return: null, notes: str(raw.notes),
  };
  if (Number.isNaN(d.adults) || Number.isNaN(d.children)) throw new Error('draft: passenger count out of range');
  for (const k of ['fuji', 'window', 'aisle', 'quiet', 'oversized', 'together', 'near_exit']) {
    const v = raw.prefs?.[k];
    if (typeof v === 'boolean') d.prefs[k] = v;
  }
  for (const k of Object.keys(DEFAULT_PRIORITIES)) {
    const v = raw.priorities?.[k];
    if (typeof v === 'number' && v >= 0 && v <= 1) d.priorities[k] = v;
  }
  if (raw.return && typeof raw.return === 'object') {
    d.return = { date: str(raw.return.date), depart_after: str(raw.return.depart_after), arrive_by: str(raw.return.arrive_by) };
    if (!d.return.date && !d.return.depart_after && !d.return.arrive_by) d.return = null;
  }
  return d;
}

// ---------------------------------------------------------------------------------------------
// Text normalization

export function normalizeText(text) {
  return String(text ?? '')
    .normalize('NFKC')
    .replace(/[āâ]/g, 'a').replace(/[ōô]/g, 'o').replace(/[ūû]/g, 'u').replace(/[ēê]/g, 'e').replace(/[īî]/g, 'i')
    .replace(/[Āā]/g, 'a').replace(/[Ōō]/g, 'o').replace(/[Ūū]/g, 'u')
    .replace(/\s+/g, ' ')
    .trim();
}

const KANJI_NUM = { 一: 1, 二: 2, 三: 3, 四: 4, 五: 5, 六: 6, 七: 7, 八: 8, 九: 9, 十: 10, 両: 2 };
function kanjiSmall(s) {
  if (!s) return null;
  if (/^\d+$/.test(s)) return +s;
  if (s === '十') return 10;
  const m = s.match(/^([一二三四五六七八九])?十([一二三四五六七八九])?$/);
  if (m) return (m[1] ? KANJI_NUM[m[1]] : 1) * 10 + (m[2] ? KANJI_NUM[m[2]] : 0);
  if (s.length === 1 && s in KANJI_NUM) return KANJI_NUM[s];
  return null;
}
const EN_NUM = { a: 1, an: 1, one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10, eleven: 11, twelve: 12, couple: 2 };
function numWord(s) {
  if (s == null) return null;
  s = String(s).toLowerCase();
  if (/^\d+$/.test(s)) return +s;
  if (s in EN_NUM) return EN_NUM[s];
  return kanjiSmall(s);
}
const NUMW = String.raw`(\d+|one|two|three|four|five|six|seven|eight|nine|ten|a|an)`;
const JNUM = '(\\d+|[一二三四五六七八九十両]+)';

// ---------------------------------------------------------------------------------------------
// Dates (always resolved in code)

function dateToUTC(iso) {
  const [y, m, d] = iso.split('-').map(Number);
  return Date.UTC(y, m - 1, d);
}
function isoFromUTC(t) {
  const d = new Date(t);
  return `${d.getUTCFullYear()}-${String(d.getUTCMonth() + 1).padStart(2, '0')}-${String(d.getUTCDate()).padStart(2, '0')}`;
}
export function addDaysISO(iso, n) {
  return isoFromUTC(dateToUTC(iso) + n * 86400000);
}
export function weekdayISO(iso) {
  return new Date(dateToUTC(iso)).getUTCDay();
}
function daysBetween(a, b) {
  return Math.round((dateToUTC(b) - dateToUTC(a)) / 86400000);
}

const EN_WEEKDAYS = [/\bsun(day)?\b/, /\bmon(day)?\b/, /\btue(s|sday)?\b|\btuseday\b/, /\bwed(nesday|nsday)?\b|\bwendsday\b/, /\bthu(r|rs|rsday)?\b|\bthrusday\b/, /\bfri(day)?\b|\bfirday\b/, /\bsat(urday|urdy|erday)?\b/];
const JA_WEEKDAYS = ['日', '月', '火', '水', '木', '金', '土'];
const MONTHS = { jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, oct: 10, nov: 11, dec: 12 };

function findWeekday(s) {
  const lower = s.toLowerCase();
  for (let i = 0; i < 7; i++) if (EN_WEEKDAYS[i].test(lower)) return { wd: i, index: lower.search(EN_WEEKDAYS[i]) };
  const m = s.match(/([日月火水木金土])曜(日)?|([日月火水木金土])(?=の(朝|昼|夜|夕方|午前|午後))/);
  if (m) return { wd: JA_WEEKDAYS.indexOf(m[1] || m[3]), index: m.index };
  return null;
}

/**
 * Resolves a date phrase relative to `today` (YYYY-MM-DD). `anchor` (optional) is the outbound date,
 * used for return phrases ("back Sunday" = the Sunday on or after the outbound date).
 * @returns {{ date: string, confidence: number } | null}
 */
export function resolveDatePhrase(phrase, today, anchor = null) {
  if (!phrase) return null;
  const s = normalizeText(phrase);
  const lower = s.toLowerCase();
  const base = anchor || today;
  let m;
  if ((m = s.match(/\b(\d{4})-(\d{1,2})-(\d{1,2})\b/))) return { date: `${m[1]}-${m[2].padStart(2, '0')}-${m[3].padStart(2, '0')}`, confidence: 1 };
  if (/day after tomorrow|明後日|あさって/.test(lower)) return { date: addDaysISO(today, 2), confidence: 1 };
  if (/\b(tomorrow|tomorow|tommorow|tommorrow|tmrw|tmr|tmrrw)\b|明日|あした|あす/.test(lower)) return { date: addDaysISO(today, 1), confidence: 1 };
  if (/\b(today|tonight|this (morning|afternoon|evening))\b|今日|本日|今夜|今晩|今朝/.test(lower)) return { date: today, confidence: 1 };
  if ((m = lower.match(/\bin (\d+|one|two|three|four|five|six|seven|a) (days?|weeks?)\b/))) {
    const n = numWord(m[1]) * (m[2].startsWith('week') ? 7 : 1);
    return { date: addDaysISO(today, n), confidence: 0.9 };
  }
  if ((m = s.match(/(\d+)日後/))) return { date: addDaysISO(today, +m[1]), confidence: 0.9 };

  // Month + day: "Dec 24", "24 December", "12/24", "12月24日", and named days
  let md = null;
  if (/new year'?s? eve|大晦日|大みそか/.test(lower)) md = [12, 31];
  else if (/new year'?s?( day)?|元日|元旦|お正月|正月/.test(lower)) md = [1, 1];
  else if (/christmas eve|クリスマスイブ|イブ/.test(lower)) md = [12, 24];
  else if (/christmas|xmas|クリスマス/.test(lower)) md = [12, 25];
  else if (/valentine|バレンタイン/.test(lower)) md = [2, 14];
  if ((m = lower.match(/\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s*(\d{1,2})(st|nd|rd|th)?\b/))) md = [MONTHS[m[1]], +m[2]];
  else if ((m = lower.match(/\b(\d{1,2})(st|nd|rd|th)?\s*(of\s+)?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b/))) md = [MONTHS[m[4]], +m[1]];
  else if ((m = s.match(/(\d{1,2})月(\d{1,2})日/))) md = [+m[1], +m[2]];
  else if ((m = s.match(/(?<![\d:])(\d{1,2})\/(\d{1,2})(?![\d/])/))) md = [+m[1], +m[2]];
  if (md && md[0] >= 1 && md[0] <= 12 && md[1] >= 1 && md[1] <= 31) {
    let y = +today.slice(0, 4);
    let iso = `${y}-${String(md[0]).padStart(2, '0')}-${String(md[1]).padStart(2, '0')}`;
    if (iso < base) iso = `${y + 1}${iso.slice(4)}`;
    return { date: iso, confidence: 0.95 };
  }
  if ((m = s.match(/(?<![\d月])(\d{1,2})日(?!後|間)/)) || (m = lower.match(/\bthe (\d{1,2})(st|nd|rd|th)\b/))) {
    const day = +m[1];
    let [y, mo] = base.split('-').map(Number);
    if (day < +base.slice(8)) { mo += 1; if (mo > 12) { mo = 1; y += 1; } }
    return { date: `${y}-${String(mo).padStart(2, '0')}-${String(day).padStart(2, '0')}`, confidence: 0.8 };
  }

  const nextWeek = /\bnext\b|来週/.test(lower);
  const thisWeek = /\bthis\b|今週/.test(lower);
  // Weekend
  if (/weekend|週末|土日/.test(lower)) {
    const sat = nextOccurrence(base, 6, true);
    if (nextWeek) return { date: weekOf(today, 1, 6), confidence: 0.75 };
    return { date: weekdayISO(base) === 0 && !anchor ? base : sat, confidence: 0.7 };
  }
  const wd = findWeekday(s);
  if (wd) {
    if (nextWeek) return { date: weekOf(today, 1, wd.wd), confidence: 0.85 };
    if (thisWeek && !anchor) {
      const d = weekOf(today, 0, wd.wd);
      return { date: d >= today ? d : nextOccurrence(today, wd.wd, true), confidence: 0.9 };
    }
    return { date: nextOccurrence(base, wd.wd, true), confidence: anchor ? 0.9 : 0.8 };
  }
  if (nextWeek && /week|週/.test(lower)) return { date: weekOf(today, 1, 1), confidence: 0.4 };
  return null;
}

function nextOccurrence(from, wd, includeSame) {
  const cur = weekdayISO(from);
  let delta = (wd - cur + 7) % 7;
  if (delta === 0 && !includeSame) delta = 7;
  return addDaysISO(from, delta);
}
/** Date of weekday `wd` in the Monday-based week `offset` weeks after the week of `today`. */
function weekOf(today, offset, wd) {
  const cur = (weekdayISO(today) + 6) % 7; // Monday = 0
  const monday = addDaysISO(today, -cur + 7 * offset);
  return addDaysISO(monday, (wd + 6) % 7);
}

// ---------------------------------------------------------------------------------------------
// Times

const TOD = {
  'early morning': [0, 480], morning: [360, 660], 'late morning': [540, 720], noon: [690, 780], afternoon: [720, 1020],
  evening: [1020, 1260], night: [1080, 1380], tonight: [1080, 1380], 'first train': [0, 420], 'last train': [1200, 1440],
  早朝: [0, 480], 始発: [0, 420], 朝: [360, 660], 午前: [360, 720], 昼: [690, 840], 午後: [720, 1020], 夕方: [1020, 1260],
  夜: [1080, 1380], 今夜: [1080, 1380], 今晩: [1080, 1380], 終電: [1200, 1440], 最終: [1200, 1440],
};

/**
 * "10", "10:30", "10am", "3pm", "10時", "10時半", "午後3時", "夜8時", "morning"
 * @returns {{ min: number, window?: [number, number] } | null}
 */
export function parseTimePhrase(phrase, hint = null) {
  if (phrase == null) return null;
  const s = normalizeText(phrase).toLowerCase();
  let m;
  if ((m = s.match(/^(\d{1,2}):(\d{2})$/))) return { min: +m[1] * 60 + +m[2] };
  if ((m = s.match(/(午前|午後|朝|夜|夕方|昼)?\s*(\d{1,2}|[一二三四五六七八九十]+)時(半|(\d{1,2})分)?/))) {
    let h = kanjiSmall(m[2]);
    const mm = m[3] === '半' ? 30 : m[4] ? +m[4] : 0;
    if (h == null) return null;
    if ((m[1] === '午後' || m[1] === '夜' || m[1] === '夕方') && h < 12) h += 12;
    else if (!m[1] && h >= 1 && h <= 5) h += 12;
    return { min: h * 60 + mm };
  }
  if ((m = s.match(/(\d{1,2})(?:[:.](\d{2}))?\s*(a\.?m\.?|p\.?m\.?)/))) {
    let h = +m[1];
    const pm = m[3].startsWith('p');
    if (pm && h < 12) h += 12;
    if (!pm && h === 12) h = 0;
    return { min: h * 60 + (m[2] ? +m[2] : 0) };
  }
  if ((m = s.match(/(\d{1,2})(?::(\d{2}))?/))) {
    let h = +m[1];
    const mm = m[2] ? +m[2] : 0;
    if (h > 29 || mm > 59) return null;
    const evening = /night|evening|tonight|夜|夕方|pm/.test(s) || hint === 'evening';
    if (h < 12 && (evening || (h >= 1 && h <= 5))) h += 12;
    return { min: h * 60 + mm };
  }
  const keys = Object.keys(TOD).sort((a, b) => b.length - a.length);
  for (const k of keys) if (s.includes(k)) return { min: TOD[k][0], window: TOD[k] };
  return null;
}

// ---------------------------------------------------------------------------------------------
// Location index (stations, places, city aliases)

const CITY_ALIASES = [
  ['osaka', 'shin-osaka'], ['大阪', 'shin-osaka'], ['おおさか', 'shin-osaka'], ['umeda', 'shin-osaka'],
  ['kobe', 'shin-kobe'], ['神戸', 'shin-kobe'], ['fukuoka', 'hakata'], ['福岡', 'hakata'],
  ['yokohama', 'shin-yokohama'], ['横浜', 'shin-yokohama'], ['kitakyushu', 'kokura'], ['北九州', 'kokura'],
  ['kurashiki', 'shin-kurashiki'], ['倉敷', 'shin-kurashiki'], ['shimonoseki', 'shin-shimonoseki'], ['下関', 'shin-shimonoseki'],
  ['onomichi', 'shin-onomichi'], ['尾道', 'shin-onomichi'], ['iwakuni', 'shin-iwakuni'], ['岩国', 'shin-iwakuni'],
  ['yamaguchi', 'shin-yamaguchi'], ['山口', 'shin-yamaguchi'], ['akashi', 'nishi-akashi'], ['明石', 'nishi-akashi'],
  ['hakone', 'odawara'], ['箱根', 'odawara'], ['izu', 'atami'], ['伊豆', 'atami'], ['nara', 'kyoto'], ['奈良', 'kyoto'],
  ['tokio', 'tokyo'], ['kioto', 'kyoto'], ['kyouto', 'kyoto'], ['toukyou', 'tokyo'], ['nagoya city', 'nagoya'],
];

const PLACE_ALIASES = {
  'fushimi-inari': ['fushimi inari shrine', '伏見稲荷', 'inari'],
  'kiyomizu-dera': ['kiyomizu', 'kiyomizudera', '清水'],
  'kinkaku-ji': ['kinkakuji', 'golden pavilion', '金閣'],
  usj: ['universal studios', 'ユニバ', 'ユニバーサル'],
  'peace-park': ['peace park', 'peace memorial park', 'atomic bomb dome', 'genbaku dome', '原爆ドーム', '平和公園'],
  miyajima: ['itsukushima', '厳島'],
  'osaka-castle': ['大阪城公園'],
  'canal-city': ['canal city'],
  'dazaifu': ['dazaifu', '太宰府'],
  'himeji-castle': ['姫路城'],
};

const safeStation = (id) => { try { return engine.stationById?.(id) || null; } catch { return null; } };

let _index = null;
function locationIndex() {
  if (_index) return _index;
  const entries = [];
  const add = (name, ref) => {
    if (!name) return;
    const n = normalizeText(name).toLowerCase();
    if (n.length < 2) return;
    entries.push({ name: n, ref });
    if (n.includes('-')) {
      entries.push({ name: n.replace(/-/g, ' '), ref });
      entries.push({ name: n.replace(/-/g, ''), ref });
    }
  };
  for (const st of engine.STATIONS || []) {
    const ref = { kind: 'station', id: st.id, stationId: st.id };
    add(st.en, ref); add(st.ja, ref); add(st.kana, ref); add(st.id, ref);
    if (st.romaji) add(st.romaji, ref);
  }
  for (const p of engine.PLACES || []) {
    const ref = { kind: p.kind === 'home' ? 'home' : 'poi', id: p.id, stationId: p.stationId };
    add(p.en, ref); add(p.ja, ref); add(p.id, ref);
    const short = p.en.split(' (')[0];
    add(short, ref);
    const words = short.split(' ');
    if (words.length > 2) add(words.slice(0, 2).join(' '), ref); // "Fushimi Inari" for "Fushimi Inari Taisha"
    for (const a of p.aliases || []) add(a, ref);
    for (const a of PLACE_ALIASES[p.id] || []) add(a, ref);
  }
  for (const [alias, id] of CITY_ALIASES) {
    // A place in the engine with this name wins (e.g. a "Yokohama" home place).
    if (entries.some((e) => e.name === alias)) continue;
    entries.push({ name: alias, ref: { kind: 'station', id, stationId: id, alias: true } });
  }
  entries.sort((a, b) => b.name.length - a.name.length);
  _index = entries;
  return entries;
}

/** Resets the cached location index (tests). */
export function _resetIndex() { _index = null; }

/** Name as heard -> { kind: 'station'|'home'|'poi', id, stationId } via engine lookups, aliases, index. */
export function resolveLocation(name) {
  if (!name) return null;
  const n = normalizeText(name).toLowerCase().replace(/\s*(station|stn\.?|駅)$/, '').trim();
  if (!n) return null;
  const exact = locationIndex().find((e) => e.name === n);
  if (exact) return exact.ref;
  const st = engine.findStation?.(n);
  if (st) return { kind: 'station', id: st.id, stationId: st.id };
  const pl = engine.findPlace?.(n);
  if (pl) return { kind: pl.kind === 'home' ? 'home' : 'poi', id: pl.id, stationId: pl.stationId };
  // Contained name ("Kyoto city", "near Kyoto Station")
  const contained = locationIndex().find((e) => e.name.length >= 3 && new RegExp(`(^|[^a-z])${escapeRe(e.name)}([^a-z]|$)`).test(n));
  return contained ? contained.ref : null;
}
function escapeRe(s) { return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); }

/** All location mentions in a text, non-overlapping, longest first, with typo tolerance. */
function findLocationMentions(text) {
  const lower = normalizeText(text).toLowerCase();
  const taken = new Array(lower.length).fill(false);
  const out = [];
  const isAscii = (s) => /^[a-z0-9 \-']+$/.test(s);
  for (const e of locationIndex()) {
    let from = 0;
    for (;;) {
      const i = lower.indexOf(e.name, from);
      if (i < 0) break;
      from = i + 1;
      const end = i + e.name.length;
      if (isAscii(e.name)) {
        if (/[a-z]/.test(lower[i - 1] || '') || /[a-z]/.test(lower[end] || '')) continue;
      }
      if (taken.slice(i, end).some(Boolean)) continue;
      // 東京都 is Tokyo, not Kyoto; 京都 inside 東京都 is blocked by longest-first + taken.
      for (let k = i; k < end; k++) taken[k] = true;
      out.push({ start: i, end, ref: e.ref, raw: text.slice(i, end) });
    }
  }
  // Typo pass over remaining latin words (edit distance via engine.findStation, len >= 5)
  const wordRe = /[a-z][a-z\-]{3,}/g;
  let m;
  while ((m = wordRe.exec(lower))) {
    const i = m.index;
    const end = i + m[0].length;
    if (taken.slice(i, end).some(Boolean)) continue;
    if (STOPWORDS.has(m[0])) continue;
    const ref = typoLookup(m[0]);
    if (ref) {
      for (let k = i; k < end; k++) taken[k] = true;
      out.push({ start: i, end, ref, raw: m[0], typo: true });
    }
  }
  return out.sort((a, b) => a.start - b.start);
}

const STOPWORDS = new Set(['tomorrow', 'morning', 'evening', 'night', 'tonight', 'saturday', 'sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'adults', 'adult', 'children', 'child', 'window', 'cheapest', 'cheap', 'green', 'seats', 'seat', 'return', 'travel', 'need', 'want', 'trip', 'there', 'before', 'after', 'around', 'arrive', 'leave', 'leaving', 'depart', 'meeting', 'people', 'family', 'with', 'from', 'back', 'next', 'this', 'week', 'weekend', 'early', 'late', 'reserved', 'ticket', 'tickets', 'train', 'quiet', 'suitcase', 'luggage', 'kids', 'wife', 'husband', 'aisle', 'fastest', 'budget', 'under', 'please', 'station', 'friends', 'partner', 'afternoon', 'today', 'thanks', 'shinkansen', 'nozomi', 'hikari', 'kodama', 'visit', 'going', 'heading', 'mornings', 'hate', 'sleep', 'class', 'first', 'last', 'near', 'view', 'tokyu', 'kyodo']);

function typoLookup(word) {
  if (word.length < 5) return null;
  const st = engine.findStation?.(word);
  if (st) return { kind: 'station', id: st.id, stationId: st.id };
  const pl = engine.findPlace?.(word);
  if (pl) return { kind: pl.kind === 'home' ? 'home' : 'poi', id: pl.id, stationId: pl.stationId };
  // Small local edit-distance check against aliases.
  for (const [alias, id] of CITY_ALIASES) if (/^[a-z]+$/.test(alias) && alias.length >= 5 && editDistance(alias, word) <= 1) return { kind: 'station', id, stationId: id, alias: true };
  return null;
}

function editDistance(a, b) {
  const dp = Array.from({ length: a.length + 1 }, (_, i) => [i, ...new Array(b.length).fill(0)]);
  for (let j = 1; j <= b.length; j++) dp[0][j] = j;
  for (let i = 1; i <= a.length; i++)
    for (let j = 1; j <= b.length; j++)
      dp[i][j] = Math.min(dp[i - 1][j] + 1, dp[i][j - 1] + 1, dp[i - 1][j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
  return dp[a.length][b.length];
}

// ---------------------------------------------------------------------------------------------
// Rule-based parser

const RETURN_EN = /\b(back|return(?:ing)?|come back|coming back|head(?:ing)? back)\b/i;
const RETURN_JA = /帰り|帰る|帰って|戻り|戻る|復路/;
const EVENT_RE = /\b(meeting|meet|appointment|appt|interview|conference|wedding|presentation|class|lecture|check-?in|reservation|dinner|lunch|show|concert|match|game|flight|tour)\b|会議|打ち合わせ|打合せ|ミーティング|面接|商談|約束|予約|結婚式|式|会食|セミナー|授業|試合|ライブ/i;

/**
 * Rule-based EN+JA parser. Never throws; returns an IntentDraft with `_conf` (field confidences).
 * @param {string} text
 * @param {{ today: string, nowMin?: number, defaultHomeId?: string }} ctx
 */
export function parseIntentFallback(text, ctx = {}) {
  const raw = normalizeText(text);
  const lower = raw.toLowerCase();
  const conf = {};
  const draft = {
    from: null, to: null, date: null, depart_after: null, depart_before: null, arrive_by: null, arrive_by_is_event: null,
    adults: null, children: null, seat_class: null, budget_yen: null, home: null, destination_place: null,
    prefs: {}, priorities: {}, return: null, notes: null,
  };

  // --- Split outbound / return clauses
  const clauses = raw.split(/(?:[,;、。!！?？]|\bthen\b|\band\b(?= (?:back|return|coming back|come back)))/i).map((c) => c.trim()).filter(Boolean);
  const outParts = [];
  const retParts = [];
  for (const c of clauses) {
    const en = c.match(RETURN_EN);
    if (en) {
      // "Kyoto Saturday back Sunday night": text before the keyword is still outbound
      if (en.index > 0) outParts.push(c.slice(0, en.index));
      retParts.push(c.slice(en.index));
    } else if (RETURN_JA.test(c)) retParts.push(c);
    else outParts.push(c);
  }
  let outText = outParts.join(' , ');
  const retText = retParts.join(' , ');
  if (!outText.trim()) outText = raw;
  const outLower = outText.toLowerCase();

  // --- Locations
  const mentions = findLocationMentions(outText);
  assignRoles(outText, mentions, draft, conf);

  // --- Date
  const dateHit = extractDatePhrase(outText);
  if (dateHit) {
    draft.date = dateHit;
    conf.date = 0.9;
  }

  // --- Times
  extractTimes(outText, draft, conf);

  // --- Passengers
  extractPassengers(lower, draft, conf);

  // --- Seat class
  if (/gran ?class|グランクラス/.test(lower)) draft.seat_class = 'gran';
  else if (/\bgreen\b|グリーン|first class|1st class|ファーストクラス/.test(lower)) draft.seat_class = 'green';
  else if (/non-?reserved|unreserved|自由席|free seat/.test(lower)) draft.seat_class = 'nonreserved';
  else if (/\breserved\b|指定席/.test(lower)) draft.seat_class = 'reserved';
  if (draft.seat_class) conf.seatClass = 0.95;

  // --- Budget
  const budget = extractBudget(raw);
  if (budget) { draft.budget_yen = budget; conf.budgetYen = 0.9; }

  // --- Preferences
  const p = draft.prefs;
  if (/fuji|富士/.test(lower)) { p.fuji = true; p.window = true; }
  if (/window|窓側|窓際|窓/.test(lower)) p.window = true;
  if (/aisle|通路側|通路/.test(lower)) p.aisle = true;
  if (/quiet|silent|静か|work on the train|仕事|laptop|パソコン|sleep on the train|nap|寝たい|寝て/.test(lower)) p.quiet = true;
  if (/sleep on the train|nap on the train|車内で寝/.test(lower)) p.window = true;
  if (/(big|large|huge|oversized|giant|massive|heavy|2|two)\s+(suitcases?|luggage|bags?|baggage)|oversized|特大荷物|大きな荷物|大きい荷物|大型の?スーツケース|大きなスーツケース|大きいスーツケース|ゴルフバッグ|golf bag|ski|スキー|snowboard|スノーボード|bike bag|自転車|stroller|ベビーカー|instrument|楽器|cello|チェロ/.test(lower) || /スーツケース.{0,5}(大き|でかい|特大)|荷物.{0,5}(大き|多い|特大)/.test(lower)) p.oversized = true;
  if (/together|side by side|next to each other|sit with|隣|並び|一緒に座/.test(lower)) p.together = true;
  if (/near (the )?exit|close to (the )?exit|quick exit|transfer quickly|tight connection|出口に近|出口近|乗り換えが近|乗換.*近/.test(lower)) p.near_exit = true;

  // --- Priorities
  const pr = draft.priorities;
  if (/cheap|cheapest|budget|lowest price|save money|cost|inexpensive|affordable|安い|安く|最安|節約|お得|格安/.test(lower)) pr.price = 1;
  if (/hate (early )?mornings?|not a morning person|sleep in|sleep longer|lie in|late riser|lazy morning|more sleep|sleep as long|朝が?苦手|朝弱い|朝は弱|ゆっくり寝|長く寝|寝坊|早起き(は|が)?(苦手|嫌|いや|したくない)|朝早いのは(嫌|無理)/.test(lower)) pr.sleep = 1;
  if (/fastest|quickest|asap|as soon as possible|as fast as|hurry|in a rush|急ぎ|最速|一番早く|早く着|なるべく早く/.test(lower)) pr.speed = 1;
  if (/comfort|comfortable|relax|spacious|roomy|luxury|ゆったり|快適|広い/.test(lower) || draft.seat_class === 'green' || draft.seat_class === 'gran') pr.comfort = 0.9;
  if (/can'?t be late|cannot be late|must not (be late|miss)|important|critical|no risk|safe(st)?\b|reliable|on time|遅れられない|絶対|大事な|重要|確実/.test(lower)) pr.reliability = 1;
  if (draft.arrive_by_is_event && pr.reliability == null) pr.reliability = 0.8;
  if (/\bkids?\b|children|子供|子ども|こども|baby|赤ちゃん|toddler/.test(lower) && pr.comfort == null) pr.comfort = 0.6;

  // --- Notes worth surfacing (no numbers needed)
  const notes = [];
  if (/baby|infant|赤ちゃん|乳児|幼児|toddler/.test(lower)) notes.push('infant');
  if (/wheelchair|車椅子|車いす/.test(lower)) notes.push('wheelchair');
  if (/pet|dog|cat|ペット|犬|猫/.test(lower)) notes.push('pet');
  if (/smok|喫煙/.test(lower)) notes.push('smoking');
  if (/\bjr pass\b|japan rail pass|ジャパンレールパス/.test(lower)) notes.push('jr-pass');
  if (/\bnozomi\b|のぞみ/.test(lower)) notes.push('train:nozomi');
  if (/\bhikari\b|ひかり/.test(lower)) notes.push('train:hikari');
  if (/\bkodama\b|こだま/.test(lower)) notes.push('train:kodama');
  if (/day trip|日帰り/.test(lower)) notes.push('day-trip');
  if (notes.length) draft.notes = notes.join(',');

  // --- Return
  if (retText || /day trip|日帰り|round trip|往復/.test(lower)) {
    const r = { date: null, depart_after: null, arrive_by: null };
    if (retText) {
      r.date = extractDatePhrase(retText);
      const tmp = { depart_after: null, arrive_by: null, depart_before: null };
      extractTimes(retText, tmp, {}, true);
      r.depart_after = tmp.depart_after;
      r.arrive_by = tmp.arrive_by;
      if (!r.date && /same day|that day|同じ日|当日|その日/.test(retText.toLowerCase())) r.date = 'same day';
    }
    if (!r.date && /day trip|日帰り/.test(lower)) {
      r.date = 'same day';
      r.depart_after = r.depart_after || '17:00';
    }
    if (r.date || r.depart_after || r.arrive_by || /round trip|往復/.test(lower)) {
      draft.return = r;
      conf.return = r.date ? 0.85 : 0.4;
    }
  }

  Object.defineProperty(draft, '_conf', { value: conf, enumerable: false });
  return draft;
}

function extractDatePhrase(text) {
  const s = normalizeText(text);
  const lower = s.toLowerCase();
  const pats = [
    /\b\d{4}-\d{1,2}-\d{1,2}\b/,
    /new year'?s? eve|new year'?s?( day)?|christmas eve|christmas|xmas|valentine'?s?( day)?|大晦日|大みそか|元日|元旦|お?正月|クリスマスイブ|クリスマス|バレンタイン/,
    /day after tomorrow|明後日|あさって/,
    /\b(tomorrow|tomorow|tommorow|tommorrow|tmrw|tmr|tmrrw)\b|明日|あした|あす/,
    /\b(today|tonight|this (morning|afternoon|evening))\b|今日|本日|今夜|今晩|今朝/,
    /\bin (\d+|one|two|three|four|five|six|seven|a) (days?|weeks?)\b|\d+日後/,
    /\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s*\d{1,2}(st|nd|rd|th)?\b|\b\d{1,2}(st|nd|rd|th)?\s*(of\s+)?(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b/,
    /\d{1,2}月\d{1,2}日/,
    /(?<![\d:])\d{1,2}\/\d{1,2}(?![\d/])/,
    /((this|next) )?weekend|(今週|来週)?末|週末|土日/,
    /(?:(?:this|next|coming)\s+)?(sun|mon|tue|wed|thu|fri|sat)[a-z]*\b|(今週|来週)の?[日月火水木金土]曜?日?|[日月火水木金土]曜日?|[日月火水木金土](?=の(朝|昼|夜|夕方|午前|午後))/,
    /(?<![\d月])\d{1,2}日(?!後|間)|\bthe \d{1,2}(st|nd|rd|th)\b/,
    /\bnext week\b|来週/,
  ];
  for (const re of pats) {
    const m = lower.match(re);
    if (m) {
      // keep "next"/"this"/来週 qualifiers that precede the match
      const pre = lower.slice(Math.max(0, m.index - 6), m.index);
      const q = /next\s*$/.test(pre) ? 'next ' : /this\s*$/.test(pre) ? 'this ' : /来週の?$/.test(pre) ? '来週' : /今週の?$/.test(pre) ? '今週' : '';
      // and the weekday right after "来週" ("来週金曜")
      return q + m[0];
    }
  }
  return null;
}

function assignRoles(text, mentions, draft, conf) {
  const lower = normalizeText(text).toLowerCase();
  const roles = mentions.map((mt) => {
    const before = lower.slice(Math.max(0, mt.start - 22), mt.start);
    const after = lower.slice(mt.end, mt.end + 8);
    if (/(\bfrom|leaving|depart(?:ing)?(?: from)?|out of|starting (?:at|from)|live in|i'm in|i am in|staying in|based in)\s*$/.test(before)) return 'from';
    if (/^\s*(駅)?\s*(から|発|を出|を出発|出発)/.test(after)) return 'from';
    if (/(\bto|\bfor|towards|into|visit(?:ing)?|go(?:ing)?(?: to)?|head(?:ing)?(?: to)?|trip to|in|at|near|around|reach|get to|be in|arrive (?:in|at))\s*$/.test(before)) return 'to';
    if (/^\s*(駅)?\s*(まで|へ|に行|に向|行き|着|に着|に\d|で\d|の近く|近く|で会議|で打ち合わせ|で(ミーティング|会議|打合せ|約束|予定))/.test(after)) return 'to';
    if (/^\s*(駅)?\s*に/.test(after)) return 'to';
    return null;
  });
  // Arrow / "X to Y" / "X - Y": first from, second to
  for (let i = 0; i + 1 < mentions.length; i++) {
    const between = lower.slice(mentions[i].end, mentions[i + 1].start);
    if (/^\s*(->|→|=>|~|〜|～|-|–|—|to|から|発|⇒)\s*$/.test(between)) {
      roles[i] = roles[i] || 'from';
      roles[i + 1] = roles[i + 1] || 'to';
    }
  }
  let fromM = null;
  let toM = null;
  mentions.forEach((m, i) => {
    if (roles[i] === 'from' && !fromM) fromM = m;
    else if (roles[i] === 'to') toM = toM && toM.ref.kind === 'poi' ? toM : m; // keep a POI over a plain station
  });
  // POI anywhere -> destination; a station named next to its own POI ("Kyoto ... Gion") is the destination too
  const poi = mentions.find((m) => m.ref.kind === 'poi' && m !== fromM);
  if (poi) {
    draft.destination_place = poi.raw;
    conf.destPlaceId = 0.9;
    if (!toM || toM.ref.kind !== 'poi') {
      // a station named as "to" stays as to only if it's the POI's station; POI implies the station anyway
      toM = poi;
    }
  }
  const unassigned = mentions.filter((m) => m !== fromM && m !== toM && m.ref.kind !== 'poi');
  if (!toM && unassigned.length) {
    // single location without cues = destination, unless it's a home area
    const cand = unassigned.filter((m) => m.ref.kind !== 'home');
    toM = cand.length ? cand[cand.length - 1] : null;
    if (toM) conf.toId = 0.75;
  }
  if (!fromM) {
    const rest = mentions.filter((m) => m !== toM && m.ref.kind !== 'poi' && !(poi && m.ref.stationId === poi.ref.stationId));
    if (rest.length) { fromM = rest[0]; conf.fromId = 0.75; }
  }
  if (fromM) {
    if (fromM.ref.kind === 'home') { draft.home = fromM.raw; conf.homePlaceId = 0.9; }
    draft.from = fromM.raw;
    conf.fromId = conf.fromId ?? 0.95;
  }
  if (toM) {
    draft.to = toM.ref.kind === 'poi' ? null : toM.raw;
    if (toM.ref.kind === 'poi') draft.to = null;
    conf.toId = conf.toId ?? 0.95;
  }
  // home place mentioned but not as from (e.g. "I live in Shibuya")
  const home = mentions.find((m) => m.ref.kind === 'home' && m !== toM);
  if (home && !draft.home) { draft.home = home.raw; conf.homePlaceId = 0.85; }
}

function extractTimes(text, draft, conf, isReturn = false) {
  const s = normalizeText(text);
  const lower = s.toLowerCase();
  const found = [];
  // Japanese clock with 時
  const jaRe = /(午前|午後|朝|夜|夕方|昼)?\s*(\d{1,2}|[一二三四五六七八九十]+)時(半|(\d{1,2})分)?/g;
  let m;
  while ((m = jaRe.exec(s))) found.push({ index: m.index, end: m.index + m[0].length, phrase: m[0] });
  // English clocks: 10:30, 10am, "by 10", "at 9"
  const enRe = /\b(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?|o'?clock)?(?![\d\/:])/gi;
  while ((m = enRe.exec(lower))) {
    if (found.some((f) => m.index >= f.index && m.index < f.end)) continue;
    const before = lower.slice(Math.max(0, m.index - 30), m.index);
    const after = lower.slice(m.index + m[0].length, m.index + m[0].length + 12);
    const strong = m[2] || m[3];
    const cue = /(by|at|after|before|around|about|until|till|from|leave|leaving|depart|departing|arrive|arriving|arrival|starts?|~|by around)\s*$/.test(before);
    if (!strong && !cue) continue;
    if (/^\s*(adults?|kids?|child|children|people|persons?|pax|yen|円|days?|weeks?|min|minutes?|hours?|h\b|st|nd|rd|th|人|名|日|月|万|k\b|,\d|\d)/.test(after)) continue;
    if (+m[1] > 24) continue;
    found.push({ index: m.index, end: m.index + m[0].length, phrase: m[0] });
  }
  const isEvent = EVENT_RE.test(lower);
  for (const f of found) {
    const before = lower.slice(Math.max(0, f.index - 40), f.index);
    const after = lower.slice(f.end, f.end + 14);
    const segBefore = before.split(/[,;、。]/).pop();
    let phrase = f.phrase;
    // carry evening/night context to bare hours ("tonight at 8", "夜8時")
    if (/night|evening|tonight|夜|夕方/.test(segBefore + after) && !/am|pm|午前|午後/.test(phrase)) phrase += ' night';
    if (/morning|朝|午前/.test(segBefore) && !/am|pm|午前|午後|朝|夜/.test(phrase)) phrase += ' am';
    const parsed = parseTimePhrase(phrase);
    if (!parsed) continue;
    const t = fmtHHMM(parsed.min);
    const around = /(around|about|approximately|~|頃|ごろ|くらい|ぐらい)/.test(segBefore.slice(-12) + after.slice(0, 4));
    const eventAfter = /^\s*(meeting|appointment|appt|interview|conference|wedding|presentation|class|lecture|dinner|lunch|show|concert|match|game|tour|check-?in)\b/.test(after);
    const arriveCue = eventAfter || /(by|before|until|till|arrive|arriving|arrival|be (in|there|at)|get (there|to)|need to be|meeting|appointment|interview|starts?|reach)\b[^,]*$/.test(segBefore) ||
      /^\s*(までに|まで|に着|着|には着|までには|から(会議|打ち合わせ|ミーティング|面接|商談|約束|予定|会食|式)|に(会議|打ち合わせ|ミーティング|面接|約束|予定)|の(会議|打ち合わせ|ミーティング|面接|約束|予定|会食))/.test(after) ||
      (EVENT_RE.test(segBefore) && /\bat\s*$/.test(segBefore));
    const departCue = /(after|leave|leaving|depart|departing|from|starting|later than|not before|no earlier than)\s*$/.test(segBefore) ||
      /^\s*(以降|発|過ぎ|すぎ|に出|に出発|出発|から(?!(会議|打ち合わせ|ミーティング|面接|商談|約束|予定|会食|式)))/.test(after);
    if (arriveCue && !departCue) {
      if (!draft.arrive_by) {
        draft.arrive_by = t;
        const ev = eventAfter || EVENT_RE.test(segBefore) || /^\s*(から|に|の)(会議|打ち合わせ|ミーティング|面接|商談|約束|予定|会食|式)/.test(after) || (isEvent && !/\b(be|arrive|get|reach)\b/.test(segBefore));
        draft.arrive_by_is_event = ev || null;
        conf.arriveByMin = 0.9;
      }
    } else if (!draft.depart_after) {
      draft.depart_after = around ? fmtHHMM(Math.max(0, parsed.min - 30)) : t;
      conf.departAfterMin = departCue ? 0.9 : 0.7;
    }
  }
  // Time-of-day words when no explicit time was found for that role
  if (!draft.depart_after && !draft.arrive_by) {
    const byNoon = /\bby (noon|lunch(time)?|midday)\b|昼までに|お昼までに|正午までに/.test(lower);
    const byEvening = /\bby (the )?(evening|dinner(time)?)\b|夕方までに|夜までに/.test(lower);
    const byMorning = /\bby (the )?morning\b|午前中に?着|朝までに|午前中に/.test(lower);
    if (byNoon) { draft.arrive_by = '12:00'; conf.arriveByMin = 0.8; }
    else if (byEvening) { draft.arrive_by = '17:00'; conf.arriveByMin = 0.7; }
    else if (byMorning) { draft.arrive_by = '12:00'; conf.arriveByMin = 0.6; }
    else {
      const keys = Object.keys(TOD).sort((a, b) => b.length - a.length);
      for (const k of keys) {
        const re = /^[a-z ]+$/.test(k) ? new RegExp(`\\b${k}\\b`) : new RegExp(k);
        if (re.test(lower)) {
          if (k === '午前' && /午前中/.test(lower)) { /* "in the morning" window */ }
          const [a, b] = TOD[k];
          draft.depart_after = fmtHHMM(a);
          draft.depart_before = fmtHHMM(b);
          conf.departAfterMin = 0.7;
          break;
        }
      }
    }
  }
}

function fmtHHMM(min) {
  const h = Math.floor(min / 60);
  const m = min % 60;
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
}

function extractPassengers(lower, draft, conf) {
  let adults = null;
  let children = null;
  let m;
  if ((m = lower.match(new RegExp(`${NUMW}\\s*(adults?|grown-?ups?)`)))) adults = numWord(m[1]);
  if ((m = lower.match(new RegExp(`${NUMW}\\s*(kids?|children|child|boys?|girls?|sons?|daughters?)`)))) children = numWord(m[1]);
  if ((m = lower.match(new RegExp(`大人\\s*${JNUM}\\s*(人|名|枚)?`)))) adults = kanjiSmall(m[1]);
  if ((m = lower.match(new RegExp(`(子供|子ども|こども|小児|キッズ|子)\\s*${JNUM}\\s*(人|名|枚)?`)))) children = kanjiSmall(m[2]);
  if (children == null && (m = lower.match(new RegExp(`${JNUM}\\s*(人|名)の(子供|子ども|こども|子)`)))) children = kanjiSmall(m[1]);
  if (children == null && /\b(my|our|a|with) (son|daughter|kid|child)\b|子連れ|息子|娘/.test(lower)) children = 1;

  let total = null;
  if ((m = lower.match(/family of (\d+|two|three|four|five|six)/))) {
    total = numWord(m[1]);
    if (adults == null && children == null) { adults = Math.min(2, total); children = Math.max(0, total - 2); conf.passengers = 0.55; }
  }
  if ((m = lower.match(/家族\s*(\d+|[一二三四五六七八九]+)\s*人/))) {
    total = kanjiSmall(m[1]);
    if (adults == null && children == null) { adults = Math.min(2, total); children = Math.max(0, total - 2); conf.passengers = 0.55; }
  }
  if (total == null && (m = lower.match(new RegExp(`${NUMW}\\s*(people|ppl|persons|pax|of us|tickets|travell?ers|passengers|seats|guests)`)))) total = numWord(m[1]);
  if (total == null && (m = lower.match(/\bfor (\d|two|three|four|five|six)\b(?!\s*(:|am|pm|o'?clock|h\b|hours?|min|days?|nights?))/))) {
    if (!/\b(by|at|after|before)\s+for\b/.test(lower)) total = numWord(m[1]);
  }
  if (total == null && (m = lower.match(new RegExp(`${JNUM}\\s*(人|名)(?!の(子供|子ども|こども|子))`))) && !/大人|子供|子ども|こども/.test(lower)) total = kanjiSmall(m[1]);
  if (total == null && /ふたり|二人|夫婦|カップル/.test(lower)) total = 2;
  if (total == null && /\bcouple\b|\bthe two of us\b|\bboth of us\b|\bme and my (wife|husband|partner|girlfriend|boyfriend|friend|mom|mother|dad|father|colleague|boss)\b|\bwith my (wife|husband|partner|girlfriend|boyfriend|friend|mom|mother|dad|father|colleague|boss)\b|妻と|夫と|彼女と|彼氏と|友達と|同僚と/.test(lower)) {
    total = 2 + (children || 0);
    if (adults == null) adults = 2;
  }
  if (total == null && /\bwith (my|our) (parents|grandparents)\b|両親と|親と/.test(lower)) {
    total = 3 + (children || 0);
    if (adults == null) adults = 3;
  }
  if (total == null && /\b(solo|alone|just me|by myself|only me)\b|一人で|ひとりで|1人で/.test(lower)) total = 1;

  if (adults == null && total != null) adults = Math.max(children ? total - children : total, children ? 1 : total);
  if (adults == null && children != null) adults = /\b(my|our)\b|子連れ/.test(lower) || children > 0 ? 1 : 0;
  if (adults != null) { draft.adults = adults; conf.passengers = conf.passengers ?? 0.9; }
  if (children != null) { draft.children = children; conf.passengers = conf.passengers ?? 0.9; }
}

function extractBudget(raw) {
  const s = normalizeText(raw).toLowerCase();
  let m;
  const amt = String.raw`(?:¥|￥|jpy\s?)?\s*(\d[\d,]*(?:\.\d+)?)\s*(k|万|千|man)?\s*(?:(\d+)\s*千)?\s*(?:yen|円|jpy)?`;
  const parse = (num, unit, sen) => {
    let v = parseFloat(num.replace(/,/g, ''));
    if (unit === 'k' || unit === '千') v *= 1000;
    if (unit === '万' || unit === 'man') v *= 10000;
    if (sen) v += +sen * 1000;
    return Math.round(v);
  };
  if ((m = s.match(new RegExp(String.raw`(?:under|below|less than|max(?:imum)?|budget(?: of| is)?|within|no more than|up to|at most|<)\s*${amt}`)))) {
    const v = parse(m[1], m[2], m[3]);
    if (v >= 1000) return v;
  }
  if ((m = s.match(new RegExp(String.raw`${amt}\s*(?:以内|以下|まで|未満|budget|max|or less)`)))) {
    const v = parse(m[1], m[2], m[3]);
    if (v >= 1000 && /円|万|千|yen|¥|k/.test(m[0])) return v;
  }
  if ((m = s.match(/予算\s*(?:は)?\s*(\d[\d,]*)\s*(万|千)?\s*円?/))) return parse(m[1], m[2]);
  return null;
}

// ---------------------------------------------------------------------------------------------
// Deterministic resolver

/**
 * IntentDraft -> TripRequest + issues + confidence. Everything here is code; nothing is trusted
 * from the model except the names and phrases it copied out of the user's text.
 * @param {object} draft
 * @param {{ today: string, nowMin?: number, defaultHomeId?: string, defaultFromId?: string }} ctx
 */
export function resolveIntent(draft, ctx = {}) {
  const today = ctx.today;
  const issues = [];
  const confidence = { ...(draft?._conf || {}) };
  const d = draft || {};

  // Locations
  let fromRef = resolveLocation(d.from);
  let homeRef = d.home ? resolveLocation(d.home) : null;
  if (d.from && !fromRef) issues.push({ field: 'fromId', message: `Unknown origin "${d.from}"` });
  if (fromRef && fromRef.kind === 'home') homeRef = fromRef;
  if (fromRef && fromRef.kind === 'poi') {
    // starting from a sight: use its station
    fromRef = { kind: 'station', id: fromRef.stationId, stationId: fromRef.stationId };
  }
  let toRef = resolveLocation(d.to);
  if (d.to && !toRef) issues.push({ field: 'toId', message: `Unknown destination "${d.to}"` });
  const placeRef = d.destination_place ? resolveLocation(d.destination_place) : null;
  if (toRef && toRef.kind === 'home') toRef = { kind: 'station', id: toRef.stationId, stationId: toRef.stationId };

  const defaultHome = ctx.defaultHomeId ? (engine.PLACES || []).find((p) => p.id === ctx.defaultHomeId) : null;
  let fromId = fromRef?.stationId || null;
  if (!fromId) {
    if (defaultHome) { fromId = defaultHome.stationId; homeRef = homeRef || { kind: 'home', id: defaultHome.id, stationId: defaultHome.stationId }; }
    else fromId = ctx.defaultFromId || 'tokyo';
    confidence.fromId = 0.5;
  }
  let toId = toRef?.stationId || null;
  let destPlaceId = null;
  if (placeRef && placeRef.kind === 'poi') {
    destPlaceId = placeRef.id;
    if (toId && toId !== placeRef.stationId && !toRef?.alias && toRef?.kind === 'station') {
      issues.push({ field: 'toId', message: `${d.destination_place} is reached from ${placeRef.stationId}, not ${toId}; using ${placeRef.stationId}` });
    }
    toId = placeRef.stationId;
    confidence.destPlaceId = confidence.destPlaceId ?? 0.9;
  } else if (toRef?.kind === 'poi') {
    destPlaceId = toRef.id;
  }
  if (!toId) {
    issues.push({ field: 'toId', message: 'Where to? No destination found' });
    confidence.toId = 0;
  }
  if (toId && fromId === toId) {
    issues.push({ field: 'toId', message: 'Origin and destination are the same station' });
    confidence.toId = Math.min(confidence.toId ?? 1, 0.2);
  }

  // Date
  let date = today;
  const dr = resolveDatePhrase(d.date, today);
  if (dr) { date = dr.date; confidence.date = Math.min(confidence.date ?? 1, dr.confidence); }
  else {
    if (d.date) issues.push({ field: 'date', message: `Could not read the date "${d.date}"` });
    // No date: today, or tomorrow when it's already late in the evening
    if (ctx.nowMin != null && ctx.nowMin > 21 * 60 + 15) date = addDaysISO(today, 1);
    confidence.date = 0.5;
  }
  if (today && date < today) {
    issues.push({ field: 'date', message: 'Date is in the past; moved to next year' });
    date = `${+date.slice(0, 4) + 1}${date.slice(4)}`;
  }
  if (today && daysBetween(today, date) > 365) issues.push({ field: 'date', message: 'Reservations open one month ahead; this date is too far out' });

  // Times
  const dep = parseTimePhrase(d.depart_after);
  const depBefore = parseTimePhrase(d.depart_before);
  const arr = parseTimePhrase(d.arrive_by, d.arrive_by && /night|evening|夜/.test(d.arrive_by) ? 'evening' : null);
  let departAfterMin = dep ? dep.min : undefined;
  let departBeforeMin = depBefore ? depBefore.min : dep?.window ? dep.window[1] : undefined;
  let arriveByMin = arr ? (arr.window && !/:/.test(d.arrive_by) ? arr.window[1] : arr.min) : undefined;
  if (arriveByMin != null && d.arrive_by_is_event) {
    arriveByMin -= MEETING_BUFFER_MIN;
    confidence.arriveByMin = Math.min(confidence.arriveByMin ?? 0.9, 0.85);
  }
  if (ctx.nowMin != null && date === today) {
    const earliest = Math.ceil((ctx.nowMin + 15) / 5) * 5;
    if (departAfterMin == null || departAfterMin < earliest) departAfterMin = earliest;
    if (arriveByMin != null && arriveByMin <= ctx.nowMin + 60) issues.push({ field: 'arriveByMin', message: 'That arrival time has already passed or is too soon today' });
  }
  if (departAfterMin != null && arriveByMin != null && arriveByMin <= departAfterMin) {
    issues.push({ field: 'arriveByMin', message: 'Arrive-by time is before the departure window' });
  }

  // Passengers
  let adults = Number.isInteger(d.adults) ? d.adults : null;
  let children = Number.isInteger(d.children) ? d.children : 0;
  if (adults == null) { adults = 1; confidence.passengers = confidence.passengers ?? (d.adults == null && !d.children ? 0.7 : 0.6); }
  adults = clamp(adults, 0, 9);
  children = clamp(children, 0, 9);
  if (adults + children === 0) { adults = 1; issues.push({ field: 'passengers', message: 'No passengers; assumed 1 adult' }); }
  if (adults + children > 9) {
    issues.push({ field: 'passengers', message: 'Online booking is limited; split groups larger than 9 (8+ qualifies for group fares)' });
  }
  if (adults === 0 && children > 0) issues.push({ field: 'passengers', message: 'Children under 12 traveling alone: check operator rules' });

  // Seat class
  let seatClass = SEAT_CLASSES.includes(d.seat_class) ? d.seat_class : 'reserved';
  if (!d.seat_class) confidence.seatClass = confidence.seatClass ?? 0.6;
  if (seatClass === 'gran') {
    issues.push({ field: 'seatClass', message: 'Gran Class does not run on the Tokaido/Sanyo Shinkansen; Green Car is the top class here' });
    seatClass = 'green';
  }

  // Prefs
  const prefs = {};
  const dp = d.prefs || {};
  for (const k of ['fuji', 'window', 'aisle', 'quiet', 'oversized', 'together']) if (dp[k] === true) prefs[k] = true;
  if (prefs.fuji) prefs.window = true;
  if (prefs.window && prefs.aisle) { delete prefs.aisle; issues.push({ field: 'prefs', message: 'Window and aisle both asked; kept window' }); }
  if (dp.near_exit && toId) prefs.nearExitAt = toId;
  if (adults + children > 1 && dp.together !== false) prefs.together = true;
  if (prefs.fuji && toId && !passesFuji(fromId, toId)) {
    delete prefs.fuji;
    issues.push({ field: 'prefs.fuji', message: 'Mt Fuji is seen between Mishima and Shin-Fuji; this route does not pass it' });
  }
  if (prefs.oversized && seatClass === 'nonreserved') {
    issues.push({ field: 'seatClass', message: 'Oversized baggage (>160 cm) needs a reserved oversized-baggage seat; switched to reserved' });
    seatClass = 'reserved';
  }

  // Priorities
  const priorities = { ...DEFAULT_PRIORITIES };
  for (const [k, v] of Object.entries(d.priorities || {})) if (k in priorities && typeof v === 'number') priorities[k] = clamp(v, 0, 1);

  // Budget
  const budgetYen = Number.isFinite(d.budget_yen) && d.budget_yen >= 1000 && d.budget_yen < 1e6 ? Math.round(d.budget_yen) : undefined;

  const request = {
    fromId, toId, date,
    passengers: { adults, children },
    seatClass, prefs, priorities,
    bookingDate: today,
  };
  if (departAfterMin != null) request.departAfterMin = departAfterMin;
  if (departBeforeMin != null && (departAfterMin == null || departBeforeMin > departAfterMin)) {
    request.departBeforeMin = departBeforeMin;
    // engine/planner.js searches departAfterMin .. departAfterMin + windowMin
    if (arriveByMin == null) request.windowMin = departBeforeMin - (departAfterMin ?? 0);
  }
  if (arriveByMin != null) request.arriveByMin = arriveByMin;
  if (budgetYen) request.budgetYen = budgetYen;
  if (homeRef?.kind === 'home') request.homePlaceId = homeRef.id;
  else if (!fromRef && defaultHome) request.homePlaceId = defaultHome.id;
  if (destPlaceId) request.destPlaceId = destPlaceId;

  // Return
  if (d.return) {
    const r = d.return;
    let rdate = null;
    if (r.date && /same day|that day|同じ日|当日|その日|日帰り/.test(r.date)) rdate = date;
    else {
      const rr = resolveDatePhrase(r.date, today, date);
      if (rr) rdate = rr.date;
    }
    if (!rdate && (r.depart_after || r.arrive_by)) rdate = date;
    if (!rdate) {
      issues.push({ field: 'return.date', message: 'Round trip: when do you come back?' });
    } else {
      if (rdate < date) {
        issues.push({ field: 'return.date', message: 'Return is before the outbound trip' });
      }
      const ret = { date: rdate };
      const rdep = parseTimePhrase(r.depart_after);
      const rarr = parseTimePhrase(r.arrive_by);
      if (rdep) ret.departAfterMin = rdep.min;
      if (rdep?.window) ret.departBeforeMin = rdep.window[1];
      if (rarr) ret.arriveByMin = rarr.window && !/:/.test(r.arrive_by) ? rarr.window[1] : rarr.min;
      request.return = ret;
    }
  }

  // notes -> request.notes (UI hints; engine ignores)
  if (d.notes) request.notes = String(d.notes).split(',').map((x) => x.trim()).filter(Boolean);
  if (request.notes?.includes('infant')) issues.push({ field: 'passengers', message: 'Infants under 6 ride free on a lap; book a child ticket only if they need their own seat', severity: 'info' });

  for (const k of ['fromId', 'toId', 'date', 'passengers', 'seatClass']) if (confidence[k] == null) confidence[k] = 0.95;
  return { request, issues, confidence };
}

function clamp(v, lo, hi) { return Math.max(lo, Math.min(hi, v)); }

const FUJI_KM = [120.7, 146.2]; // Mishima .. Shin-Fuji, operating km (engine/stations.js)
function passesFuji(fromId, toId) {
  const a = safeStation(fromId)?.km;
  const b = safeStation(toId)?.km;
  if (a == null || b == null) return true;
  const lo = Math.min(a, b);
  const hi = Math.max(a, b);
  const mishima = safeStation('mishima')?.km ?? FUJI_KM[0];
  const shinFuji = safeStation('shin-fuji')?.km ?? FUJI_KM[1];
  return lo <= mishima && hi >= shinFuji;
}

// ---------------------------------------------------------------------------------------------
// LLM prompt

const FEW_SHOT = [
  {
    text: 'Kyoto this Saturday morning, 2 adults 1 kid, window seat with Fuji view, back Sunday night',
    out: { from: null, to: 'Kyoto', date: 'this Saturday', depart_after: 'morning', depart_before: null, arrive_by: null, arrive_by_is_event: null, adults: 2, children: 1, seat_class: null, budget_yen: null, home: null, destination_place: null, prefs: { fuji: true, window: true }, priorities: {}, return: { date: 'Sunday', depart_after: 'night', arrive_by: null }, notes: null },
  },
  {
    text: '明日の朝、渋谷から新大阪まで。10時半から会議、遅れられない',
    out: { from: '渋谷', to: '新大阪', date: '明日', depart_after: '朝', depart_before: null, arrive_by: '10:30', arrive_by_is_event: true, adults: null, children: null, seat_class: null, budget_yen: null, home: '渋谷', destination_place: null, prefs: {}, priorities: { reliability: 1 }, return: null, notes: null },
  },
  {
    text: 'I have a meeting near Kyoto Station at 10, cheapest way, I hate early mornings',
    out: { from: null, to: 'Kyoto', date: null, depart_after: null, depart_before: null, arrive_by: '10:00', arrive_by_is_event: true, adults: null, children: null, seat_class: null, budget_yen: null, home: null, destination_place: null, prefs: {}, priorities: { price: 1, sleep: 1 }, return: null, notes: null },
  },
  {
    text: 'fushimi inari next fri w/ my wife, big suitcase, green car, under 40k',
    out: { from: null, to: null, date: 'next Friday', depart_after: null, depart_before: null, arrive_by: null, arrive_by_is_event: null, adults: 2, children: null, seat_class: 'green', budget_yen: 40000, home: null, destination_place: 'Fushimi Inari', prefs: { oversized: true, together: true }, priorities: { comfort: 0.9 }, return: null, notes: null },
  },
];

/**
 * Builds the self-contained intent prompt (the sampler is memoryless).
 * @param {string} text
 * @param {{ today: string, nowMin?: number, defaultHomeId?: string }} ctx
 */
export function intentPrompt(text, ctx = {}) {
  const wd = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'][weekdayISO(ctx.today)];
  const examples = FEW_SHOT.map((e) => `Input: ${e.text}\nOutput: ${JSON.stringify(e.out)}`).join('\n\n');
  return [
    `You turn a traveller's request for a Shinkansen trip (Tokaido/Sanyo line, Tokyo to Hakata) into JSON. promptVersion=${INTENT_PROMPT_VERSION}.`,
    `The request may be English, Japanese or mixed, typed or dictated, with typos.`,
    `Today is ${wd} ${ctx.today}. Do NOT compute dates: copy the date phrase exactly as said ("this Saturday", "明日", "来週金曜", "Dec 24"); code resolves it.`,
    `Times: write "HH:MM" 24-hour when a clock time is said (10 -> "10:00", 3pm -> "15:00", 夜8時 -> "20:00"), else copy the phrase ("morning", "朝").`,
    `arrive_by is the time they must be at the destination. If it is the START of a meeting/event, set arrive_by_is_event true (code subtracts a buffer).`,
    `Names: copy station, city, neighbourhood and sight names as heard. "from" = origin, "home" = neighbourhood they leave from (Shibuya, Shinjuku...), "destination_place" = a sight (Fushimi Inari, Dotonbori...). If only one place is given it is the destination.`,
    `prefs: fuji (wants Mt Fuji view), window, aisle, quiet, oversized (big suitcase / luggage over 160 cm / ski / stroller), together, near_exit. Only set what is said or clearly implied.`,
    `priorities 0..1, only when expressed: price (cheap), sleep (hates early mornings, wants to sleep in), speed (fast), comfort, reliability (can't be late).`,
    `seat_class: nonreserved (自由席), reserved (指定席), green (グリーン, first class), gran. return: only if they mention coming back.`,
    `Use null for anything not said. Never invent values. Output ONLY the JSON object, no prose.`,
    '',
    examples,
    '',
    `Input: ${String(text).slice(0, 400)}`,
    'Output:',
  ].join('\n');
}

// ---------------------------------------------------------------------------------------------
// understand()

const _cache = new Map();
const CACHE_MAX = 50;

/**
 * Free text -> TripRequest. LLM first (quick tier, short timeout), rules as fallback and as a
 * merge partner. Never rejects.
 * @param {string} text
 * @param {{ today: string, nowMin?: number, defaultHomeId?: string }} ctx
 * @param {*} sampler artifact sampler or null
 * @param {{ timeoutMs?: number, onRules?: (r) => void, cache?: boolean }} [opts]
 * @returns {Promise<{ request, issues, confidence, source: 'llm'|'rules', draft, diagnostics: string[] }>}
 */
export async function understand(text, ctx, sampler, opts = {}) {
  const t0 = Date.now();
  const rulesDraft = parseIntentFallback(text, ctx);
  const rules = resolveIntent(rulesDraft, ctx);
  const rulesResult = { ...rules, source: 'rules', draft: rulesDraft, diagnostics: [], promptVersion: null };
  opts.onRules?.(rulesResult);
  if (!sampler || typeof sampler.json !== 'function' && typeof sampler !== 'function') return rulesResult;
  if (!String(text || '').trim()) return rulesResult;

  const key = `${INTENT_PROMPT_VERSION}|${ctx.today}|${ctx.defaultHomeId || ''}|${normalizeText(text).toLowerCase()}`;
  let draftRaw;
  try {
    if (opts.cache !== false && _cache.has(key)) draftRaw = _cache.get(key);
    else {
      const p = callJson(sampler, intentPrompt(text, ctx), { modelTier: 'quick' });
      draftRaw = await withTimeout(p, opts.timeoutMs ?? 6000);
      _cache.set(key, draftRaw);
      if (_cache.size > CACHE_MAX) _cache.delete(_cache.keys().next().value);
    }
  } catch (e) {
    return { ...rulesResult, diagnostics: [`llm-error:${e?.code || e?.message || e}`] };
  }
  let llmDraft;
  try {
    llmDraft = validateDraft(draftRaw);
  } catch (e) {
    _cache.delete(key);
    return { ...rulesResult, diagnostics: [`llm-invalid:${e.message}`] };
  }
  const merged = mergeDrafts(llmDraft, rulesDraft, ctx, text);
  const resolved = resolveIntent(merged.draft, ctx);
  // If the LLM produced something that does not resolve while rules did, keep the rules' value.
  const diagnostics = [...merged.diagnostics, `latency:${Date.now() - t0}ms`];
  if (!resolved.request.toId && rules.request.toId) {
    return { ...rulesResult, diagnostics: [...diagnostics, 'llm-unresolved-destination'] };
  }
  return { ...resolved, source: 'llm', draft: merged.draft, diagnostics, promptVersion: INTENT_PROMPT_VERSION };
}

/**
 * Merge: LLM values win when they resolve; rules fill what the LLM left null; a model value that
 * does not resolve (hallucinated station/place, unreadable date) is replaced by the rules value.
 */
export function mergeDrafts(llm, rules, ctx, text = null) {
  const out = { ...llm, prefs: { ...(rules.prefs || {}), ...(llm.prefs || {}) }, priorities: { ...(rules.priorities || {}), ...(llm.priorities || {}) } };
  const diagnostics = [];
  // Evidence check: a place the model names must be one the user's text actually mentions.
  const evidence = text != null ? mentionedRefs(text) : null;
  for (const k of ['from', 'to', 'home', 'destination_place']) {
    const ref = out[k] ? resolveLocation(out[k]) : null;
    if (out[k] && !ref) {
      diagnostics.push(`llm-unknown-${k}:${out[k]}`);
      out[k] = rules[k] ?? null;
    } else if (ref && evidence && !evidence.has(ref.id) && !evidence.has(`station:${ref.stationId}`)) {
      diagnostics.push(`llm-unsupported-${k}:${out[k]}`);
      out[k] = rules[k] ?? null;
    }
    if (out[k] == null && rules[k] != null) out[k] = rules[k];
  }
  // Explicit cue words ("from X", "X から", "X → Y") make the rules' roles near-certain: on conflict they win.
  for (const [k, ck] of [['from', 'fromId'], ['to', 'toId']]) {
    const rc = rules._conf?.[ck] ?? 0;
    if (rc >= 0.95 && rules[k] && out[k]) {
      const a = resolveLocation(out[k])?.stationId;
      const b = resolveLocation(rules[k])?.stationId;
      if (a && b && a !== b) { diagnostics.push(`llm-conflict-${k}:${out[k]}`); out[k] = rules[k]; }
    }
  }
  // The model must have taken names from the text: a resolved location the rules did not see
  // anywhere in the text is suspicious only if the rules found a different one.
  if (out.date && !resolveDatePhrase(out.date, ctx.today)) { diagnostics.push(`llm-bad-date:${out.date}`); out.date = rules.date; }
  // Date arithmetic is code's job: an ISO date the user never typed is a model computation. Prefer
  // the phrase the rules found ("this Saturday"), resolved in code.
  if (out.date && /^\d{4}-\d{2}-\d{2}$/.test(out.date) && text != null && !normalizeText(text).includes(out.date)) {
    diagnostics.push(`llm-computed-date:${out.date}`);
    out.date = rules.date ?? null;
  }
  if (out.return?.date && /^\d{4}-\d{2}-\d{2}$/.test(out.return.date) && text != null && !normalizeText(text).includes(out.return.date) && rules.return?.date) {
    out.return = { ...out.return, date: rules.return.date };
  }
  if (out.date == null) out.date = rules.date;
  for (const k of ['depart_after', 'depart_before', 'arrive_by']) {
    if (out[k] && !parseTimePhrase(out[k])) { diagnostics.push(`llm-bad-${k}:${out[k]}`); out[k] = rules[k]; }
    if (out[k] == null && rules[k] != null) out[k] = rules[k];
  }
  if (out.arrive_by_is_event == null) out.arrive_by_is_event = rules.arrive_by_is_event;
  for (const k of ['adults', 'children', 'seat_class', 'budget_yen', 'notes']) if (out[k] == null && rules[k] != null) out[k] = rules[k];
  if (!out.return && rules.return) out.return = rules.return;
  Object.defineProperty(out, '_conf', { value: { ...(rules._conf || {}) }, enumerable: false });
  return { draft: out, diagnostics };
}

/** Ids (and `station:<id>`) of every location the text mentions, by the same matcher the rules use. */
function mentionedRefs(text) {
  const set = new Set();
  for (const m of findLocationMentions(text)) {
    set.add(m.ref.id);
    if (m.ref.stationId) set.add(`station:${m.ref.stationId}`);
  }
  return set;
}

async function callJson(sampler, prompt, opts) {
  if (typeof sampler.json === 'function') return sampler.json(prompt, opts);
  const r = await sampler(prompt, opts);
  return parseJsonLoose(r?.text);
}

/** Extracts the first JSON object from model text (handles ```json fences and prose around it). */
export function parseJsonLoose(text) {
  if (text && typeof text === 'object') return text;
  const s = String(text ?? '');
  const start = s.indexOf('{');
  const end = s.lastIndexOf('}');
  if (start < 0 || end <= start) throw new Error('no JSON object in model output');
  return JSON.parse(s.slice(start, end + 1));
}

export function withTimeout(p, ms) {
  let timer;
  return Promise.race([
    p,
    new Promise((_, rej) => { timer = setTimeout(() => rej({ code: 'timeout' }), ms); }),
  ]).finally(() => clearTimeout(timer));
}

/** Clears the intent cache (tests). */
export function _clearIntentCache() { _cache.clear(); }
