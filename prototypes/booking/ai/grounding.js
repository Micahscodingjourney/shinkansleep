// Grounding: slot filling and the number/entity consistency checker.
//
// Principle (docs/AI.md section 1.3 and 2.4): numbers come from code, words from the model.
// The model writes delexicalized templates ("Leaves {dep_time}, so you sleep until {wake_time}").
// Code fills the slots from Option.facts and then checks the final text: every time, yen amount,
// percentage, duration and plain number must be backed by a fact, every station named must be one
// the facts mention, and no forbidden claim ("guaranteed", "必ず") may appear.
//
// Pure ES module, no Node APIs, no engine import (station names are passed in or come from the
// built-in list below so the checker also runs before the engine is loaded).

/** Station names on the Tokaido + Sanyo corridor (en, ja). Ids match engine/stations.js. */
export const CORRIDOR_STATION_NAMES = [
  ['tokyo', 'Tokyo', '東京'], ['shinagawa', 'Shinagawa', '品川'], ['shin-yokohama', 'Shin-Yokohama', '新横浜'],
  ['odawara', 'Odawara', '小田原'], ['atami', 'Atami', '熱海'], ['mishima', 'Mishima', '三島'],
  ['shin-fuji', 'Shin-Fuji', '新富士'], ['shizuoka', 'Shizuoka', '静岡'], ['kakegawa', 'Kakegawa', '掛川'],
  ['hamamatsu', 'Hamamatsu', '浜松'], ['toyohashi', 'Toyohashi', '豊橋'], ['mikawa-anjo', 'Mikawa-Anjo', '三河安城'],
  ['nagoya', 'Nagoya', '名古屋'], ['gifu-hashima', 'Gifu-Hashima', '岐阜羽島'], ['maibara', 'Maibara', '米原'],
  ['kyoto', 'Kyoto', '京都'], ['shin-osaka', 'Shin-Osaka', '新大阪'], ['shin-kobe', 'Shin-Kobe', '新神戸'],
  ['nishi-akashi', 'Nishi-Akashi', '西明石'], ['himeji', 'Himeji', '姫路'], ['aioi', 'Aioi', '相生'],
  ['okayama', 'Okayama', '岡山'], ['shin-kurashiki', 'Shin-Kurashiki', '新倉敷'], ['fukuyama', 'Fukuyama', '福山'],
  ['shin-onomichi', 'Shin-Onomichi', '新尾道'], ['mihara', 'Mihara', '三原'],
  ['higashi-hiroshima', 'Higashi-Hiroshima', '東広島'], ['hiroshima', 'Hiroshima', '広島'],
  ['shin-iwakuni', 'Shin-Iwakuni', '新岩国'], ['tokuyama', 'Tokuyama', '徳山'], ['shin-yamaguchi', 'Shin-Yamaguchi', '新山口'],
  ['asa', 'Asa', '厚狭'], ['shin-shimonoseki', 'Shin-Shimonoseki', '新下関'], ['kokura', 'Kokura', '小倉'],
  ['hakata', 'Hakata', '博多'],
];

export class GroundingError extends Error {
  constructor(code, detail) {
    super(`${code}: ${detail}`);
    this.code = code;
    this.detail = detail;
  }
}

// ---------------------------------------------------------------------------------------------
// Number extraction

const FULLWIDTH = /[０-９．，：％]/g;
function toHalfWidth(s) {
  return s.replace(FULLWIDTH, (c) => {
    const map = { '．': '.', '，': ',', '：': ':', '％': '%' };
    return map[c] ?? String.fromCharCode(c.charCodeAt(0) - 0xfee0);
  });
}

const KANJI_DIGIT = { 〇: 0, 零: 0, 一: 1, 二: 2, 三: 3, 四: 4, 五: 5, 六: 6, 七: 7, 八: 8, 九: 9, 両: 2 };
const KANJI_UNIT = { 十: 10, 百: 100, 千: 1000 };

/** Kanji numeral up to 9999 ("二十五" -> 25, "千五百" -> 1500). Returns null if not a numeral. */
export function kanjiToNumber(s) {
  if (!s) return null;
  let total = 0;
  let cur = null;
  for (const ch of s) {
    if (ch in KANJI_DIGIT) cur = (cur ?? 0) * 10 + KANJI_DIGIT[ch];
    else if (ch in KANJI_UNIT) {
      total += (cur ?? 1) * KANJI_UNIT[ch];
      cur = null;
    } else return null;
  }
  return total + (cur ?? 0);
}

/** Parses "14,170", "1.5", "１２", "十五", "1万4170", "1.4万" -> number. */
function parseNum(raw) {
  if (raw == null) return null;
  let s = toHalfWidth(String(raw)).replace(/,/g, '').trim();
  const man = s.match(/^([\d.]+|[〇零一二三四五六七八九十百千]+)万([\d]+|[〇零一二三四五六七八九十百千]+)?$/);
  if (man) {
    const a = /\d/.test(man[1]) ? parseFloat(man[1]) : kanjiToNumber(man[1]);
    const b = man[2] ? (/\d/.test(man[2]) ? parseInt(man[2], 10) : kanjiToNumber(man[2])) : 0;
    return Math.round(a * 10000 + b);
  }
  if (/^\d+(\.\d+)?$/.test(s)) return parseFloat(s);
  return kanjiToNumber(s);
}

const EN_UNITS = ['zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten', 'eleven',
  'twelve', 'thirteen', 'fourteen', 'fifteen', 'sixteen', 'seventeen', 'eighteen', 'nineteen'];
const EN_TENS = { twenty: 20, thirty: 30, forty: 40, fifty: 50, sixty: 60, seventy: 70, eighty: 80, ninety: 90 };

const NUM = String.raw`\d[\d,]*(?:\.\d+)?`;
const KNUM = '[〇零一二三四五六七八九十百千両]+';
const ANYNUM = `(?:${NUM}|${KNUM})`;

// Japanese words that contain numerals but are not quantities ("十分" = enough, "一番" = most).
const JA_IGNORE = /十分|一時的|一番|一緒|一度|一部|唯一|万一|一応|一気|一般|一旦|一本|一つ|第一|統一/g;

// Tokens that contain digits but are names, not quantities.
const IGNORE_TOKENS = /\b(?:N700S?|N700A|N700|E\d{1,2}|S\s?Work|[A-Z]{2,}\d+)\b/g;

/**
 * Extracts every numeric mention from a text.
 * @returns {{raw:string, kind:'time'|'yen'|'percent'|'duration'|'number'|'date', value:number|string, parts?:number[], ambiguous12h?:boolean}[]}
 */
export function extractMentions(text) {
  let s = toHalfWidth(String(text ?? '')).replace(IGNORE_TOKENS, ' ').replace(JA_IGNORE, (w) => ' '.repeat(w.length));
  const out = [];
  const take = (re, fn) => {
    s = s.replace(re, (...m) => {
      const r = fn(m);
      if (r) (Array.isArray(r) ? r : [r]).forEach((x) => out.push({ raw: m[0], ...x }));
      return ' '.repeat(m[0].length);
    });
  };

  // ISO and Japanese dates
  take(/\b(\d{4})-(\d{2})-(\d{2})\b/g, (m) => ({ kind: 'date', value: `${m[1]}-${m[2]}-${m[3]}` }));
  take(new RegExp(`(${ANYNUM})月(${ANYNUM})日`, 'g'), (m) => ({ kind: 'date', value: `${pad(parseNum(m[1]))}-${pad(parseNum(m[2]))}` }));
  take(/\b(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b/gi, (m) => ({
    kind: 'date', value: `${pad(MONTHS[m[1].slice(0, 3).toLowerCase()])}-${pad(+m[2])}`,
  }));

  // Japanese clock times: 午前/午後 7時12分, 7時半, ７時
  take(new RegExp(`(午前|午後)?\\s*(${ANYNUM})時(?![間的])(?:(半)|(${ANYNUM})分)?`, 'g'), (m) => {
    let h = parseNum(m[2]);
    const min = m[3] ? 30 : m[4] ? parseNum(m[4]) : 0;
    if (h == null || min == null) return null;
    if (m[1] === '午後' && h < 12) h += 12;
    if (m[1] === '午前' && h === 12) h = 0;
    return { kind: 'time', value: h * 60 + min, ambiguous12h: !m[1] && h <= 12 && false };
  });
  // Clock "6:05", "06:05 pm", "6.05am" (dot only with am/pm)
  take(/\b(\d{1,2}):(\d{2})\s*(a\.?m\.?|p\.?m\.?)?(?![\d])/gi, (m) => clock(+m[1], +m[2], m[3]));
  take(/\b(\d{1,2})(?:\.(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)(?![a-z])/gi, (m) => clock(+m[1], m[2] ? +m[2] : 0, m[3]));

  // Yen
  take(new RegExp(`[¥￥]\\s?(${NUM}(?:万\\d*)?)`, 'g'), (m) => ({ kind: 'yen', value: parseNum(m[1]) }));
  take(new RegExp(`(${NUM}万(?:${NUM})?|${KNUM}万(?:${KNUM})?|${NUM}|${KNUM})\\s?(?:yen|JPY|円)`, 'gi'), (m) => ({ kind: 'yen', value: parseNum(m[1]) }));

  // Percent
  take(new RegExp(`(${NUM}|${KNUM})\\s?(?:%|パーセント|percent|per cent)`, 'gi'), (m) => ({ kind: 'percent', value: parseNum(m[1]) }));

  // Durations: "1 h 5 min", "1h05", "1 hour 5 minutes", "1時間5分", "half an hour", "an hour and a half"
  take(/\ban hour and a half\b|\bone and a half hours?\b/gi, () => ({ kind: 'duration', value: 90, parts: [1, 30] }));
  take(/\bhalf an hour\b|\bhalf-hour\b/gi, () => ({ kind: 'duration', value: 30, parts: [] }));
  take(/\ba quarter(?: of an hour)?\b/gi, () => ({ kind: 'duration', value: 15, parts: [] }));
  take(new RegExp(`(${ANYNUM})\\s?(?:時間)(?:\\s?(${ANYNUM})\\s?分)?`, 'g'), (m) => {
    const h = parseNum(m[1]);
    const mm = m[2] ? parseNum(m[2]) : 0;
    return { kind: 'duration', value: h * 60 + mm, parts: m[2] ? [h, mm] : [h] };
  });
  take(/\b(\d+)\s?(?:h|hr|hrs|hours?)\s?(?:(\d{1,2})\s?(?:m|min|mins|minutes?)?)?\b/gi, (m) => {
    const h = +m[1];
    const mm = m[2] ? +m[2] : 0;
    return { kind: 'duration', value: h * 60 + mm, parts: m[2] ? [h, mm] : [h] };
  });
  take(new RegExp(`(${NUM}|${KNUM})\\s?(?:min|mins|minutes?|分)(?![a-z])`, 'gi'), (m) => ({ kind: 'duration', value: parseNum(m[1]), parts: [] }));

  // Plain digits and kanji numerals
  take(new RegExp(NUM, 'g'), (m) => ({ kind: 'number', value: parseNum(m[0]) }));
  take(new RegExp(`[〇零一二三四五六七八九十百千]{1,6}`, 'g'), (m) => {
    // single 一 is too common inside words (一番, 一緒), only count it with a counter after it
    if (m[0] === '一') return null;
    const v = kanjiToNumber(m[0]);
    return v == null ? null : { kind: 'number', value: v };
  });

  // English number words
  const words = s.toLowerCase().match(/\b[a-z]+(?:-[a-z]+)?\b/g) || [];
  for (let i = 0; i < words.length; i++) {
    const w = words[i];
    let v = null;
    if (w.includes('-')) {
      const [t, u] = w.split('-');
      if (t in EN_TENS && EN_UNITS.indexOf(u) > 0) v = EN_TENS[t] + EN_UNITS.indexOf(u);
    } else if (EN_UNITS.includes(w)) v = EN_UNITS.indexOf(w);
    else if (w in EN_TENS) v = EN_TENS[w];
    else if (w === 'dozen') v = 12;
    if (v == null) continue;
    // "one" is usually a pronoun ("the cheapest one"); count it only before a unit noun.
    if (w === 'one' && !/^(adults?|child(ren)?|kids?|hours?|minutes?|seats?|tickets?|persons?|people|stops?|trains?|yen|car|transfer|change)$/.test(words[i + 1] || '')) continue;
    out.push({ raw: w, kind: 'number', value: v });
  }
  return out;
}

const MONTHS = { jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, oct: 10, nov: 11, dec: 12 };
function pad(n) { return String(n).padStart(2, '0'); }
function clock(h, m, ampm) {
  if (h > 29 || m > 59) return null;
  const ap = (ampm || '').toLowerCase().replace(/\./g, '');
  if (ap === 'pm' && h < 12) h += 12;
  if (ap === 'am' && h === 12) h = 0;
  return { kind: 'time', value: h * 60 + m, ambiguous12h: !ap && h <= 12 };
}

// ---------------------------------------------------------------------------------------------
// Fact sheet -> allowed values

const YEN_KEY = /(price|yen|fare|saving|cost|fee|total|delta_yen|refund|budget)/;
const MIN_KEY = /(_min|_mins|minutes|duration)$/;
const PCT_KEY = /(^|_)p_[a-z0-9_]*$|(^|_)(prob|pct|percent)$|_(pct|percent|prob)$/;

/** Builds the sets of allowed numbers, times, dates and station ids from a facts object. */
export function allowedFromFacts(facts) {
  const numbers = new Set();
  const times = new Set();
  const dates = new Set();
  const addNum = (n) => {
    if (typeof n !== 'number' || !isFinite(n)) return;
    numbers.add(n);
    numbers.add(Math.abs(n));
    numbers.add(Math.round(n));
    numbers.add(Math.abs(Math.round(n)));
  };
  const addTime = (min) => {
    const t = ((min % 1440) + 1440) % 1440;
    times.add(t);
    const h = Math.floor(t / 60);
    addNum(h);
    addNum(h % 12 === 0 ? 12 : h % 12);
    addNum(t % 60);
  };
  const addDuration = (min) => {
    addNum(min);
    if (Math.abs(min) >= 60) {
      addNum(Math.floor(Math.abs(min) / 60));
      addNum(Math.abs(min) % 60);
    }
  };
  for (const [key, value] of Object.entries(facts || {})) {
    if (value == null) continue;
    if (typeof value === 'number') {
      addNum(value);
      if (PCT_KEY.test(key) && value < 1 && !Number.isInteger(value)) addNum(Math.round(value * 100));
      if (MIN_KEY.test(key)) addDuration(value);
      if (/_time$|Min$/.test(key) && !MIN_KEY.test(key)) addTime(value);
      continue;
    }
    if (Array.isArray(value)) {
      for (const v of value) for (const m of extractMentions(String(v))) record(m);
      continue;
    }
    for (const m of extractMentions(String(value))) record(m);
  }
  function record(m) {
    if (m.kind === 'time') addTime(m.value);
    else if (m.kind === 'date') {
      dates.add(m.value);
      if (/^\d{4}-/.test(m.value)) {
        const [, mo, d] = m.value.split('-');
        dates.add(`${mo}-${d}`);
        addNum(+mo);
        addNum(+d);
      }
    } else if (m.kind === 'duration') {
      addDuration(m.value);
      (m.parts || []).forEach(addNum);
    } else addNum(m.value);
  }
  return { numbers, times, dates };
}

/** Station ids named anywhere in a text (longest match first, so 東京都 does not read as 京都). */
export function stationsIn(text, names = CORRIDOR_STATION_NAMES) {
  const s = String(text ?? '');
  const found = new Set();
  const lower = s.toLowerCase();
  // Japanese: scan left to right, longest name at each position.
  const jaNames = names.map(([id, , ja]) => [id, ja]).sort((a, b) => b[1].length - a[1].length);
  for (let i = 0; i < s.length; ) {
    const hit = jaNames.find(([, ja]) => ja && s.startsWith(ja, i));
    if (hit) {
      found.add(hit[0]);
      i += hit[1].length;
    } else i++;
  }
  // English: word boundary, tolerant to "Shin Osaka" / "Shinosaka".
  for (const [id, en] of names) {
    const base = en.toLowerCase();
    const variants = [base, base.replace(/-/g, ' '), base.replace(/-/g, '')];
    for (const v of variants) {
      const re = new RegExp(`(^|[^a-z-])${v.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}(?![a-z])`);
      const m = re.exec(lower);
      if (m) {
        // "Osaka" inside "Shin-Osaka" is not "Osaka"; "Hiroshima" inside "Higashi-Hiroshima" is not Hiroshima.
        const before = lower.slice(Math.max(0, m.index + m[1].length - 9), m.index + m[1].length);
        if (/(shin|higashi|nishi|mikawa|gifu)[- ]?$/.test(before)) continue;
        found.add(id);
        break;
      }
    }
  }
  return found;
}

const ALWAYS_FORBIDDEN = [/\bguarantee[ds]?\b/i, /\bdefinitely\b/i, /\b100 ?%/i, /必ず/, /保証/, /\bpromise[sd]?\b/i, /\bnever (?:late|delayed)\b/i];
const DISRUPTION_WORDS = [/\bcancel(?:led|ed|lation)?\b/i, /\bsuspend(?:ed)?\b/i, /運休/, /運転見合わせ/];

/**
 * Checks that every number/time/yen/percent/date/station in `text` is supported by `facts`.
 * @param {string} text final text (slots already filled)
 * @param {Object<string,string|number>} facts
 * @param {{ allowedStations?: string[], allowDisruptionWords?: boolean, extraNumbers?: number[], maxLength?: number }} [opts]
 * @returns {{ ok: boolean, violations: string[] }}
 */
export function checkGrounded(text, facts, opts = {}) {
  const violations = [];
  const allowed = allowedFromFacts(facts);
  (opts.extraNumbers || []).forEach((n) => allowed.numbers.add(n));
  for (const m of extractMentions(text)) {
    if (!mentionOk(m, allowed)) violations.push(`number:${m.raw.trim()}`);
  }
  // Stations: allowed = those named in facts or passed explicitly.
  const allowedStations = new Set(opts.allowedStations || []);
  for (const v of Object.values(facts || {})) if (typeof v === 'string' || Array.isArray(v)) for (const id of stationsIn([].concat(v).join(' '))) allowedStations.add(id);
  for (const id of stationsIn(text)) if (!allowedStations.has(id)) violations.push(`station:${id}`);
  for (const re of ALWAYS_FORBIDDEN) if (re.test(text)) violations.push(`claim:${re.source}`);
  const disruption = opts.allowDisruptionWords || /cancel|suspend/i.test(String(facts?.status ?? ''));
  if (!disruption) for (const re of DISRUPTION_WORDS) if (re.test(text)) violations.push(`claim:${re.source}`);
  if (opts.maxLength && String(text).length > opts.maxLength) violations.push(`length:${String(text).length}`);
  return { ok: violations.length === 0, violations };
}

function mentionOk(m, allowed) {
  switch (m.kind) {
    case 'time':
      return allowed.times.has(m.value % 1440) || (m.ambiguous12h && allowed.times.has((m.value + 12 * 60) % 1440));
    case 'date':
      return allowed.dates.has(m.value);
    case 'duration':
      return allowed.numbers.has(m.value) || ((m.parts || []).length > 0 && m.parts.every((p) => allowed.numbers.has(p)));
    default:
      return allowed.numbers.has(m.value);
  }
}

// ---------------------------------------------------------------------------------------------
// Templates

const SLOT_RE = /\{([a-zA-Z0-9_]+)\}/g;

/** Slot keys used by a template. */
export function slotsOf(template) {
  return [...String(template ?? '').matchAll(SLOT_RE)].map((m) => m[1]);
}

/**
 * Validates a raw model template BEFORE filling: every slot must be a known fact key and the text
 * outside the slots must contain no number at all (the model may not write numbers).
 */
export function checkTemplate(template, facts, opts = {}) {
  const violations = [];
  if (typeof template !== 'string' || !template.trim()) return { ok: false, violations: ['empty'] };
  for (const k of slotsOf(template)) if (!(k in (facts || {})) || facts[k] == null) violations.push(`unknown-slot:${k}`);
  const bare = template.replace(SLOT_RE, ' ');
  for (const m of extractMentions(bare)) violations.push(`raw-number:${m.raw.trim()}`);
  if (/[{}]/.test(bare)) violations.push('broken-slot');
  const max = opts.maxLength ?? 220;
  if (template.length > max) violations.push(`length:${template.length}`);
  return { ok: violations.length === 0, violations };
}

/** Formats one fact value for display: yen keys -> "¥14,170" / "14,170円", *_min -> "25 min" / "25分". */
export function formatFact(key, value, lang = 'en') {
  if (value == null) return '';
  if (Array.isArray(value)) return value.join(lang === 'ja' ? '、' : ', ');
  if (typeof value !== 'number') return String(value);
  if (PCT_KEY.test(key)) {
    // Percent facts are integers (engine convention: p_late_10 = 8 means 8%); a non-integer below 1 is a fraction.
    const pct = value < 1 && !Number.isInteger(value) ? Math.round(value * 100) : Math.round(value);
    return `${pct}%`;
  }
  if (YEN_KEY.test(key)) {
    const n = Math.round(value).toLocaleString('en-US');
    return lang === 'ja' ? `${n}円` : `¥${n}`;
  }
  if (MIN_KEY.test(key)) {
    const v = Math.abs(Math.round(value));
    if (v >= 60) {
      const h = Math.floor(v / 60);
      const m = v % 60;
      if (lang === 'ja') return m ? `${h}時間${m}分` : `${h}時間`;
      return m ? `${h} h ${m} min` : `${h} h`;
    }
    return lang === 'ja' ? `${v}分` : `${v} min`;
  }
  return String(value);
}

/**
 * Replaces `{key}` slots with formatted facts. Throws GroundingError('unknown-slot') when a slot
 * has no fact, so a template can never silently render "undefined".
 */
export function fillSlots(template, facts, opts = {}) {
  const lang = opts.lang || 'en';
  return String(template).replace(SLOT_RE, (_, k) => {
    if (!facts || !(k in facts) || facts[k] == null) throw new GroundingError('unknown-slot', k);
    return formatFact(k, facts[k], lang);
  });
}

/**
 * The whole pipeline for one model sentence: template check -> fill -> grounding check.
 * @returns {{ ok: true, text: string } | { ok: false, violations: string[] }}
 */
export function renderGrounded(template, facts, opts = {}) {
  const t = checkTemplate(template, facts, opts);
  if (!t.ok) return { ok: false, violations: t.violations };
  let text;
  try {
    text = fillSlots(template, facts, opts);
  } catch (e) {
    return { ok: false, violations: [`${e.code || 'fill'}:${e.detail || e.message}`] };
  }
  const g = checkGrounded(text, facts, opts);
  return g.ok ? { ok: true, text } : { ok: false, violations: g.violations };
}
