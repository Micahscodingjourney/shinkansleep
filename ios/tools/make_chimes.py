#!/usr/bin/env python3
"""Generate Shinkansleep's original "station chime" alarm sounds.

Each sound is a short ORIGINAL melody (written for Shinkansleep, not a copy of any real
station departure melody), synthesised with bell / marimba-like tones, repeated with a
gentle volume build: it starts soft and reaches full level after about 14 seconds.

Output: mono, 44.1 kHz, 16-bit linear PCM in a Core Audio Format (.caf) container, 20 s,
written to ios/Shinkansleep/Resources/Sounds/. AlarmKit plays them through
`AlertConfiguration.AlertSound.named("<file>.caf")` (the extension is required).

    python3 ios/tools/make_chimes.py          # needs numpy
"""

from __future__ import annotations

import pathlib
import struct

import numpy as np

RATE = 44_100
LENGTH_S = 20.0
OUT = pathlib.Path(__file__).resolve().parent.parent / "Shinkansleep" / "Resources" / "Sounds"


def midi_hz(note: int) -> float:
    return 440.0 * 2 ** ((note - 69) / 12)


def bell(freq: float, dur: float) -> np.ndarray:
    """Soft bell: inharmonic partials with different decays."""
    t = np.arange(int(dur * RATE)) / RATE
    partials = [(1.0, 1.0, 2.2), (2.0, 0.45, 3.5), (2.76, 0.25, 5.0), (5.4, 0.08, 8.0)]
    wave = sum(a * np.sin(2 * np.pi * freq * r * t) * np.exp(-d * t) for r, a, d in partials)
    attack = np.minimum(1.0, t / 0.006)
    return wave * attack


def marimba(freq: float, dur: float) -> np.ndarray:
    """Wooden bar: fundamental + 4th harmonic (tuned bar), fast decay."""
    t = np.arange(int(dur * RATE)) / RATE
    wave = np.sin(2 * np.pi * freq * t) * np.exp(-4.5 * t)
    wave += 0.35 * np.sin(2 * np.pi * freq * 4 * t) * np.exp(-11 * t)
    wave += 0.12 * np.sin(2 * np.pi * freq * 10 * t) * np.exp(-25 * t)
    attack = np.minimum(1.0, t / 0.003)
    return wave * attack


def render(phrase: list[tuple[int | None, float]], voice, tempo: float, bass: list[int] | None = None) -> np.ndarray:
    """Repeats `phrase` (MIDI note or None for a rest, length in beats) until LENGTH_S."""
    total = int(LENGTH_S * RATE)
    out = np.zeros(total + RATE * 3)
    beat = 60.0 / tempo
    pos = 0.0
    bar = 0
    while pos < LENGTH_S:
        for i, (note, beats) in enumerate(phrase):
            if pos >= LENGTH_S:
                break
            if note is not None:
                tone = voice(midi_hz(note), 2.5)
                start = int(pos * RATE)
                out[start:start + len(tone)] += tone
            if bass and i == 0:
                low = bell(midi_hz(bass[bar % len(bass)]), 3.0) * 0.35
                start = int(pos * RATE)
                out[start:start + len(low)] += low
            pos += beats * beat
        bar += 1
        pos += beat  # a breath between repeats
    out = out[:total]
    # Gentle build: 20% → 100% over the first 14 s, short fade at the very end.
    t = np.arange(total) / RATE
    build = 0.2 + 0.8 * np.clip(t / 14.0, 0, 1) ** 1.5
    fade = np.clip((LENGTH_S - t) / 0.4, 0, 1)
    out *= build * fade
    peak = np.max(np.abs(out)) or 1.0
    return out / peak * 0.85


def write_caf(path: pathlib.Path, samples: np.ndarray) -> None:
    """Minimal CAF: 'desc' (16-bit little-endian signed integer PCM, mono) + 'data'."""
    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2").tobytes()
    lpcm_flags = 2  # kCAFLinearPCMFormatFlagIsLittleEndian (signed integer is implied)
    desc = struct.pack(">dIIIIII", float(RATE), 0x6C70636D, lpcm_flags, 2, 1, 1, 16)
    with path.open("wb") as f:
        f.write(b"caff" + struct.pack(">HH", 1, 0))
        f.write(b"desc" + struct.pack(">q", len(desc)) + desc)
        f.write(b"data" + struct.pack(">q", len(pcm) + 4) + struct.pack(">I", 0) + pcm)


# Original melodies (MIDI note, beats). Major pentatonic shapes, written for Shinkansleep.
CHIMES = {
    # Bright and rising: the first train of the day pulling in.
    "chime-morning-platform": (
        [(72, 0.5), (76, 0.5), (79, 0.5), (84, 1.0), (81, 0.5), (79, 0.5), (76, 1.0), (None, 0.5),
         (74, 0.5), (76, 0.5), (79, 1.5)],
        bell, 112, [48, 53]),
    # Soft and floating, like petals drifting past the window.
    "chime-sakura-breeze": (
        [(69, 1.0), (72, 0.5), (74, 0.5), (76, 1.0), (74, 0.5), (72, 0.5), (69, 1.0), (None, 0.5),
         (67, 0.5), (69, 1.5)],
        marimba, 96, [45, 41]),
    # A warm call-and-answer for a seaside terminus.
    "chime-harbour-lights": (
        [(67, 0.5), (71, 0.5), (74, 1.0), (None, 0.5), (72, 0.5), (71, 0.5), (67, 1.0), (None, 0.5),
         (64, 0.5), (67, 0.5), (69, 0.5), (71, 1.5)],
        marimba, 104, [43, 40]),
    # Slow, sparkling bells for a quiet snowy morning.
    "chime-snow-country": (
        [(79, 1.0), (76, 1.0), (74, 0.5), (76, 0.5), (79, 1.0), (None, 0.5), (81, 0.5), (79, 0.5),
         (74, 1.5)],
        bell, 84, [52, 47]),
}


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    for name, (phrase, voice, tempo, bass) in CHIMES.items():
        samples = render(phrase, voice, tempo, bass)
        path = OUT / f"{name}.caf"
        write_caf(path, samples)
        print(f"{path.name}: {len(samples) / RATE:.1f} s, {path.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
