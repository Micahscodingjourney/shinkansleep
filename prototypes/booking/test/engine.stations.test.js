import { describe, it, expect } from 'vitest';
import { STATIONS, findStation, stationById, direction, stationsBetween } from '../engine/stations.js';
import { PLACES, findPlace, placeById } from '../engine/places.js';

const IOS_IDS = ['tokyo', 'shinagawa', 'shin-yokohama', 'odawara', 'atami', 'mishima', 'shin-fuji', 'shizuoka', 'kakegawa',
  'hamamatsu', 'toyohashi', 'mikawa-anjo', 'nagoya', 'gifu-hashima', 'maibara', 'kyoto', 'shin-osaka', 'shin-kobe',
  'nishi-akashi', 'himeji', 'aioi', 'okayama', 'shin-kurashiki', 'fukuyama', 'shin-onomichi', 'mihara',
  'higashi-hiroshima', 'hiroshima', 'shin-iwakuni', 'tokuyama', 'shin-yamaguchi', 'asa', 'shin-shimonoseki', 'kokura', 'hakata'];

describe('stations', () => {
  it('lists Tokyo..Hakata in order with the iOS StationCatalog ids and increasing km', () => {
    expect(STATIONS.map((s) => s.id)).toEqual(IOS_IDS);
    for (let i = 1; i < STATIONS.length; i++) expect(STATIONS[i].km).toBeGreaterThan(STATIONS[i - 1].km);
    expect(stationById('shin-osaka').km).toBe(552.6);
    expect(stationById('hakata').km).toBe(1174.9);
  });
  it('finds stations by English, macrons, kanji, kana, aliases and small typos', () => {
    expect(findStation('Kyōto')?.id).toBe('kyoto');
    expect(findStation('京都')?.id).toBe('kyoto');
    expect(findStation('きょうと')?.id).toBe('kyoto');
    expect(findStation('KYOTO')?.id).toBe('kyoto');
    expect(findStation('Shin-Ōsaka')?.id).toBe('shin-osaka');
    expect(findStation('Osaka')?.id).toBe('shin-osaka');
    expect(findStation('新大阪駅')?.id).toBe('shin-osaka');
    expect(findStation('Hakkata')?.id).toBe('hakata');
    expect(findStation('Nagoyq')?.id).toBe('nagoya');
    expect(findStation('Fukuoka')?.id).toBe('hakata');
    expect(findStation('Gotham')).toBeNull();
    expect(findStation('')).toBeNull();
  });
  it('knows direction and stations in between', () => {
    expect(direction('tokyo', 'kyoto')).toBe('down');
    expect(direction('kyoto', 'tokyo')).toBe('up');
    expect(stationsBetween('kyoto', 'nagoya')).toEqual(['maibara', 'gifu-hashima']);
  });
  it('only lets Mizuho/Sakura stop between Shin-Osaka and Hakata', () => {
    for (const s of STATIONS) {
      if (s.stops.mizuho || s.stops.sakura) expect(s.km).toBeGreaterThanOrEqual(552.6);
    }
  });
});

describe('places', () => {
  it('has ~25 homes and POIs pointing at real stations', () => {
    expect(PLACES.length).toBeGreaterThanOrEqual(25);
    for (const p of PLACES) expect(() => stationById(p.stationId)).not.toThrow();
    expect(PLACES.some((p) => p.kind === 'home')).toBe(true);
    expect(PLACES.filter((p) => p.stationId === 'kyoto').length).toBeGreaterThanOrEqual(5);
  });
  it('finds places by name in English and Japanese', () => {
    expect(findPlace('Fushimi Inari')?.id).toBe('fushimi-inari');
    expect(findPlace('伏見稲荷大社')?.stationId).toBe('kyoto');
    expect(findPlace('kinkakuji')?.id).toBe('kinkaku-ji');
    expect(findPlace('Shibuya')?.stationId).toBe('tokyo');
    expect(findPlace('USJ')?.stationId).toBe('shin-osaka');
    expect(placeById('miyajima')?.stationId).toBe('hiroshima');
    expect(findPlace('Atlantis')).toBeNull();
  });
});
