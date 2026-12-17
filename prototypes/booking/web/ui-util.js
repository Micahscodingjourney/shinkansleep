// Small DOM + format helpers. Every dynamic string goes in as text, never as markup.

/**
 * h('div', { class: 'x', onclick: fn, 'aria-label': 'y' }, 'text', child, [more])
 * Strings become text nodes. null/false children are skipped.
 */
export function h(tag, attrs, ...kids) {
  const el = document.createElement(tag);
  if (attrs) {
    for (const [k, v] of Object.entries(attrs)) {
      if (v == null || v === false) continue;
      if (k.startsWith('on') && typeof v === 'function') el.addEventListener(k.slice(2), v);
      else if (k === 'class') el.className = v;
      else if (k === 'style' && typeof v === 'object') Object.assign(el.style, v);
      else if (k === 'text') el.textContent = v;
      else if (k in el && typeof v !== 'string') el[k] = v;
      else el.setAttribute(k, v === true ? '' : String(v));
    }
  }
  append(el, kids);
  return el;
}

function append(el, kids) {
  for (const c of kids) {
    if (c == null || c === false) continue;
    if (Array.isArray(c)) append(el, c);
    else if (c instanceof Node) el.append(c);
    else el.append(document.createTextNode(String(c)));
  }
}

/** A static SVG snippet we wrote ourselves (icons only, never model text). */
export function icon(svg) {
  const t = document.createElement('template');
  t.innerHTML = svg.trim();
  return t.content.firstChild;
}

export const fujiIcon = (cls = 'fujiglyph') => icon(`<svg class="${cls}" viewBox="0 0 24 16" aria-hidden="true"><use href="#fuji"/></svg>`);
export const trainIcon = (cls = 'tinytrain') => icon(`<svg class="${cls}" viewBox="0 0 1040 120" aria-hidden="true"><use href="#train"/></svg>`);

export const yen = n => (n < 0 ? '−' : '') + '¥' + Math.abs(Math.round(n || 0)).toLocaleString('en-US');

export function hhmm(min) {
  if (min == null || Number.isNaN(min)) return '--:--';
  const m = ((Math.round(min) % 1440) + 1440) % 1440;
  return String(Math.floor(m / 60)).padStart(2, '0') + ':' + String(m % 60).padStart(2, '0');
}

export function dur(min) {
  min = Math.round(Math.abs(min || 0));
  const hh = Math.floor(min / 60), mm = min % 60;
  return hh ? `${hh}h${mm ? String(mm).padStart(2, '0') : ''}` : `${mm} min`;
}

const WD = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const MO = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
export function niceDate(iso) {
  if (!iso) return '';
  const d = new Date(iso + 'T00:00:00Z');
  if (Number.isNaN(d.getTime())) return iso;
  return `${WD[d.getUTCDay()]} ${d.getUTCDate()} ${MO[d.getUTCMonth()]}`;
}

export function parseHM(s) {
  const m = /^(\d{1,2}):(\d{2})$/.exec(s || '');
  return m ? +m[1] * 60 + +m[2] : null;
}

/** Japan "now": today's date and minutes since midnight in JST. */
export function jstNow() {
  const d = new Date(Date.now() + 9 * 3600e3);
  return { today: d.toISOString().slice(0, 10), nowMin: d.getUTCHours() * 60 + d.getUTCMinutes() };
}

export function hash(s) {
  let x = 2166136261;
  for (let i = 0; i < s.length; i++) { x ^= s.charCodeAt(i); x = Math.imul(x, 16777619); }
  return x >>> 0;
}

export function sourceBadge(source) {
  const ai = source === 'llm' || source === 'ai' || source === 'model' || source === 'mixed';
  return h('span', { class: 'src ' + (ai ? 'llm' : 'rules'), title: ai ? 'Written by the AI model, checked by code' : 'Deterministic rules, no AI model' }, ai ? 'AI' : 'rules');
}

export const pct = p => {
  if (p == null || Number.isNaN(p)) return '–';
  const v = p * 100;
  return v < 1 ? '<1%' : Math.round(v) + '%';
};
