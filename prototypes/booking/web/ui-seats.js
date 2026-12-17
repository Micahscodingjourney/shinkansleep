// Seat map: 16-car strip + seat grid of the chosen car.
import { h, fujiIcon } from './ui-util.js';

const CLS_NAME = { nonreserved: 'Non-reserved', reserved: 'Reserved', green: 'Green', gran: 'Gran' };
const FEAT = { window: 'window', aisle: 'aisle', middle: 'middle', fuji: 'Fuji side', oversized: 'big-luggage space', nearDoor: 'near door', outlet: 'outlet', quietZone: 'quiet zone', tableRow: 'table row', 's-work': 'work car' };

export const carOfSeat = id => Number(String(id).split('-')[0]);

/**
 * @param {object} o
 * o.cars Car[], o.car current car no, o.selected string[], o.recommended string[],
 * o.need passengers, o.cls fare seat class, o.fuji 'A'|'E'|null, o.dir 'down'|'up',
 * o.toName, o.onCar(no), o.onSeat(id)
 */
export function renderSeatMap(o) {
  const wrap = h('div', { class: 'seatmap' });
  const byNo = new Map(o.cars.map(c => [c.no, c]));
  // Train runs left to right. Car 1 is the Osaka/Hakata end, so it leads going "down".
  const order = [...o.cars].sort((a, b) => (o.dir === 'down' ? b.no - a.no : a.no - b.no));
  const sel = new Set(o.selected);
  const rec = new Set(o.recommended || []);
  const selCars = new Set(o.selected.map(carOfSeat));
  const recCars = new Set((o.recommended || []).map(carOfSeat));

  const strip = h('div', { class: 'cars', role: 'group', 'aria-label': 'Cars' },
    order.map((c, i) => {
      const free = c.seats.filter(s => !s.taken).length;
      const last = i === order.length - 1;
      return h('button', {
        type: 'button',
        class: `car c-${c.cls}${last ? ' nose' : ''}${i === 0 ? ' tail' : ''}`,
        'aria-pressed': String(c.no === o.car),
        'aria-label': `Car ${c.no}, ${CLS_NAME[c.cls] || c.cls}, ${c.cls === 'nonreserved' ? 'no seat booking' : free + ' seats free'}${recCars.has(c.no) ? ', recommended' : ''}${selCars.has(c.no) ? ', your seats' : ''}`,
        onclick: () => o.onCar(c.no),
      },
      h('b', null, String(c.no)),
      selCars.has(c.no) ? h('i', { class: 'dot sel' }) : recCars.has(c.no) ? h('i', { class: 'dot rec' }) : null);
    }));

  const dirline = h('div', { class: 'dirline' },
    h('span', null, 'Rear'),
    h('span', { class: 'arrow' }, `Direction of travel → ${o.toName}`));

  const car = byNo.get(o.car) || order[0];
  const usable = carUsable(car, o.cls);
  const head = h('div', { class: 'carhead' },
    h('div', null,
      h('b', null, `Car ${car.no}`), ' · ', CLS_NAME[car.cls] || car.cls,
      car.note && !/^(green car|non-reserved)$/i.test(car.note) ? h('span', { class: 'carnote' }, ' · ' + car.note) : null),
    h('span', { class: 'need' }, `${o.selected.length}/${o.need} picked`));

  let body;
  if (car.cls === 'nonreserved') {
    body = h('p', { class: 'empty' }, 'Non-reserved car: sit anywhere free, no seat booking. Your fare is for a reserved seat, so pick another car.');
  } else {
    const letters = car.letters;
    const split = letters.length === 5 ? 3 : 2; // 3+2 ordinary, 2+2 Green
    const fujiCol = letters.find(L => car.seats.some(s => s.letter === L && (s.features || []).includes('fuji'))) || null;
    const colHead = h('div', { class: 'seatrow headrow', 'aria-hidden': 'true' },
      h('span', { class: 'rowno' }),
      letters.map((L, i) => [
        i === split ? h('span', { class: 'aisle' }) : null,
        h('span', { class: 'colh' + (L === fujiCol ? ' fujicol' : '') }, L === fujiCol ? fujiIcon() : null, L),
      ]));
    const rows = [];
    const maxRow = Math.max(...car.seats.map(s => s.row));
    for (let r = 1; r <= maxRow; r++) {
      const seats = letters.map(L => car.seats.find(s => s.row === r && s.letter === L));
      rows.push(h('div', { class: 'seatrow' },
        h('span', { class: 'rowno', 'aria-hidden': 'true' }, String(r)),
        seats.map((s, i) => {
          const aisle = i === split ? h('span', { class: 'aisle', 'aria-hidden': 'true' }) : null;
          if (!s) return [aisle, h('span', { class: 'seat none' })];
          const isSel = sel.has(s.id), isRec = rec.has(s.id);
          const feats = (s.features || []);
          const fuji = feats.includes('fuji');
          const label = [`Seat ${s.row}${s.letter}`, ...feats.map(f => FEAT[f] || f), isRec ? 'recommended' : '', s.taken ? 'taken' : ''].filter(Boolean).join(', ');
          return [aisle, h('button', {
            type: 'button',
            class: `seat${s.taken ? ' taken' : ''}${isSel ? ' sel' : ''}${isRec ? ' rec' : ''}${fuji ? ' fuji' : ''}${feats.includes('oversized') ? ' big' : ''}`,
            'aria-pressed': String(isSel),
            'aria-label': label,
            title: label,
            disabled: s.taken || !usable,
            onclick: () => o.onSeat(s.id),
          }, s.taken ? '' : s.letter)];
        })));
    }
    body = h('div', { class: 'grid' + (usable ? '' : ' off') },
      !usable ? h('p', { class: 'empty' }, `Your fare is ${CLS_NAME[o.cls] || o.cls}. Pick a ${CLS_NAME[o.cls] || o.cls} car.`) : null,
      colHead, rows);
  }

  const legend = h('div', { class: 'legend', 'aria-hidden': 'true' },
    h('span', null, h('i', { class: 'lg rec' }), 'Recommended'),
    h('span', null, h('i', { class: 'lg sel' }), 'Yours'),
    h('span', null, h('i', { class: 'lg taken' }), 'Taken'),
    o.fuji ? h('span', null, fujiIcon(), 'Fuji side') : null);

  wrap.append(strip, dirline, head, legend, body);
  return wrap;
}

export function carUsable(car, cls) {
  if (car.cls === 'nonreserved') return false;
  if (!cls) return true;
  if (cls === 'reserved') return car.cls === 'reserved';
  return car.cls === cls;
}
