// Shinkansen pass-by with gusts and smoke puffs, drawn over the phone screen.
// Same idea as docs/preview: an SVG train (#train symbol) slides across, a canvas draws air.

const reduce = () => matchMedia('(prefers-reduced-motion: reduce)').matches;

export function makeFx(fx) {
  const cv = fx.querySelector('canvas');
  const cx = cv.getContext('2d');
  let parts = [];
  let running = false;
  let looping = false;

  function size() {
    const r = fx.getBoundingClientRect();
    cv.width = Math.max(1, r.width * devicePixelRatio);
    cv.height = Math.max(1, r.height * devicePixelRatio);
    cx.setTransform(devicePixelRatio, 0, 0, devicePixelRatio, 0, 0);
  }

  function gust(p, a) {
    const e = 1 - (1 - p.life) ** 2;
    const x = p.x, y = p.y - e * 4, len = p.len * (0.35 + 0.9 * e), s = p.s, th = p.th;
    const amp = len * 0.08;
    cx.beginPath(); cx.moveTo(x, y);
    let ex = x, ey = y;
    for (let i = 1; i <= 14; i++) { const u = i / 14; ex = x + s * len * u; ey = y - amp * Math.sin(u * Math.PI * 1.6); cx.lineTo(ex, ey); }
    if (p.curl) {
      const r = Math.max(len * 0.13, th * 2), cy = ey - r;
      for (let i = 1; i <= 24; i++) { const q = i / 24 * Math.PI * 1.7, rad = r * (1 - q / (Math.PI * 2.6)); cx.lineTo(ex + s * rad * Math.sin(q), cy + rad * Math.cos(q)); }
    }
    cx.lineCap = cx.lineJoin = 'round';
    cx.strokeStyle = `rgba(255,255,255,${a * 0.45})`; cx.lineWidth = th * 2.6; cx.stroke();
    cx.strokeStyle = `rgba(148,179,217,${a})`; cx.lineWidth = th; cx.stroke();
  }

  function puff(p, a) {
    const e = 1 - (1 - p.life) ** 2;
    const r = p.r0 + p.grow * e;
    const g = cx.createRadialGradient(p.x, p.y, r * 0.1, p.x, p.y, r);
    g.addColorStop(0, `rgba(236,240,248,${0.7 * a})`);
    g.addColorStop(0.6, `rgba(205,214,232,${0.45 * a})`);
    g.addColorStop(1, 'rgba(205,214,232,0)');
    cx.fillStyle = g;
    cx.beginPath(); cx.arc(p.x, p.y, r, 0, Math.PI * 2); cx.fill();
  }

  function loop() {
    looping = true;
    const r = fx.getBoundingClientRect();
    cx.clearRect(0, 0, r.width, r.height);
    parts = parts.filter(p => p.life < 1);
    for (const p of parts) {
      p.life = Math.min(1, p.life + p.v); p.x += p.dx; p.y += p.dy || 0; p.dx *= 0.965;
      const a = Math.max(0, Math.min(p.life / 0.08, 1) * (1 - p.life) ** 1.3);
      if (a < 0.01) continue;
      if (p.kind === 'puff') puff(p, a); else gust(p, a * 0.9);
    }
    if (parts.length || running) requestAnimationFrame(loop); else looping = false;
  }

  /** dir 1 = left to right. big = the booking-confirm pass (longer, slower, more smoke). */
  function passBy(dir = 1, { big = false, onDone } = {}) {
    const r = fx.getBoundingClientRect();
    if (reduce()) {
      const t = document.createElement('div');
      t.className = 'runner';
      t.style.cssText = `width:180px;left:${r.width / 2 - 90}px;top:${r.height * 0.42}px;opacity:0;transition:opacity .35s`;
      t.innerHTML = '<svg viewBox="0 0 1040 120"><use href="#train"/></svg>';
      fx.append(t);
      requestAnimationFrame(() => { t.style.opacity = 1; });
      setTimeout(() => { t.style.opacity = 0; setTimeout(() => { t.remove(); onDone?.(); }, 350); }, 650);
      return;
    }
    size();
    const w = big ? Math.max(560, r.width * 1.6) : (r.width < 400 ? 440 : 520);
    const dur = big ? 1500 : 900;
    const y = big ? r.height * 0.44 : r.height * (0.34 + Math.random() * 0.2);
    const el = document.createElement('div');
    el.className = 'runner';
    el.style.top = y + 'px';
    el.style.width = w + 'px';
    el.innerHTML = `<svg viewBox="0 0 1040 120" style="width:100%;${dir < 0 ? 'transform:scaleX(-1)' : ''}"><use href="#train"/></svg>`;
    fx.append(el);
    const from = dir > 0 ? -w - 20 : r.width + 20, to = dir > 0 ? r.width + 20 : -w - 20;
    const lines = [...Array(6)].map((_, i) => {
      const s = document.createElement('div');
      s.className = 'speed';
      s.style.top = (y + 10 + i * (w * 0.022)) + 'px';
      s.style.width = (60 + Math.random() * 90) + 'px';
      fx.append(s);
      return s;
    });
    const ease = 'cubic-bezier(.55,0,.35,1)';
    const anim = el.animate([{ transform: `translateX(${from}px)` }, { transform: `translateX(${to}px)` }], { duration: dur, easing: ease });
    lines.forEach((s, i) => s.animate([{ transform: `translateX(${from + w * 0.3}px)`, opacity: 0 }, { opacity: 1, offset: 0.4 }, { transform: `translateX(${to}px)`, opacity: 0 }], { duration: dur, delay: i * 25, easing: ease }));
    running = true;
    if (!looping) loop();
    const t0 = performance.now();
    const h = w * 120 / 1040;
    (function emit() {
      const k = (performance.now() - t0) / dur;
      if (k > 1) { running = false; return; }
      const m = new DOMMatrix(getComputedStyle(el).transform).m41;
      const tail = dir > 0 ? m + 10 : m + w - 10;
      if (Math.random() < 0.6) parts.push({ kind: 'gust', x: tail, y: y + h * 0.25 + Math.random() * h * 0.6, dx: -dir * (2 + Math.random() * 3), s: -dir, len: 50 + Math.random() * 90, curl: Math.random() < 0.4, th: 1.4 + Math.random() * 1.4, life: 0, v: 0.014 + Math.random() * 0.01 });
      if (Math.random() < (big ? 0.9 : 0.55)) parts.push({ kind: 'puff', x: tail - dir * Math.random() * 30, y: y + h * (0.55 + Math.random() * 0.4), dx: -dir * (0.6 + Math.random() * 1.6), dy: -0.25 - Math.random() * 0.4, r0: 6 + Math.random() * 8, grow: (big ? 46 : 30) + Math.random() * 26, life: 0, v: 0.012 + Math.random() * 0.01 });
      requestAnimationFrame(emit);
    })();
    try { navigator.vibrate?.([10, 300, 20]); } catch { /* not supported */ }
    anim.onfinish = () => { el.remove(); lines.forEach(s => s.remove()); onDone?.(); };
  }

  return { passBy };
}
