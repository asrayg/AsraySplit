#!/usr/bin/env python3
"""Generates the bundled alarm sounds (original tones, no third-party audio).

iOS plays at most 30 seconds of a notification sound, so each file is 28 s. Written as 16-bit WAV, then
converted to IMA4 CAF with macOS `afconvert` (smaller, and a format notification sounds accept).

    python3 scripts/make-alarm-sounds.py
"""
import math
import os
import struct
import subprocess
import tempfile
import wave

RATE = 22050
SECONDS = 28
OUT = os.path.join(os.path.dirname(__file__), "..", "AsraySplit", "Resources", "Sounds")


def tone(freqs, t):
    # Slightly square-ish (odd harmonics) so it cuts through on a phone speaker.
    v = 0.0
    for f in freqs:
        v += math.sin(2 * math.pi * f * t) + 0.3 * math.sin(2 * math.pi * 3 * f * t) + 0.12 * math.sin(2 * math.pi * 5 * f * t)
    return v / len(freqs) / 1.42


def envelope(pos, length, attack=0.008, release=0.02):
    return min(1.0, pos / attack, (length - pos) / release) if length > 0 else 0.0


def beacon(t):
    # Four quick 1.2 kHz beeps, then a pause; repeats every second. Classic alarm-clock cadence.
    cycle = t % 1.0
    beep = int(cycle / 0.12)
    pos = cycle - beep * 0.12
    if beep < 4 and pos < 0.08:
        return tone([1200], t) * envelope(pos, 0.08)
    return 0.0


def siren(t):
    # Two-tone rising/falling sweep, growing louder over the first 10 s.
    sweep = 700 + 500 * (0.5 - 0.5 * math.cos(2 * math.pi * t / 1.6))
    phase = 2 * math.pi * (700 * t + 500 * (t / 2 - 1.6 / (4 * math.pi) * math.sin(2 * math.pi * t / 1.6)))
    _ = sweep
    ramp = min(1.0, 0.45 + t / 18)
    return (math.sin(phase) + 0.25 * math.sin(3 * phase)) / 1.25 * ramp


def chime(t):
    # A bright three-note arpeggio (C6–E6–G6) every 1.5 s with a ringing decay, then louder repeats.
    cycle = t % 1.5
    notes = [1046.5, 1318.5, 1568.0]
    v = 0.0
    for i, f in enumerate(notes):
        start = i * 0.18
        if cycle >= start:
            d = cycle - start
            v += math.sin(2 * math.pi * f * d) * math.exp(-d * 3.2) * envelope(d, 10, attack=0.004, release=0.0001)
    ramp = min(1.0, 0.5 + t / 16)
    return v / 1.6 * ramp


def write(name, fn):
    os.makedirs(OUT, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        wav_path = os.path.join(tmp, name + ".wav")
        with wave.open(wav_path, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(RATE)
            frames = bytearray()
            for i in range(RATE * SECONDS):
                t = i / RATE
                fade = min(1.0, (SECONDS - t) / 0.05)
                sample = max(-1.0, min(1.0, fn(t) * 0.95 * fade))
                frames += struct.pack("<h", int(sample * 32767))
            w.writeframes(bytes(frames))
        out = os.path.join(OUT, f"alarm-{name}.caf")
        subprocess.run(["afconvert", "-f", "caff", "-d", "ima4", wav_path, out], check=True)
        print(out, os.path.getsize(out), "bytes")


if __name__ == "__main__":
    write("beacon", beacon)
    write("siren", siren)
    write("chime", chime)
