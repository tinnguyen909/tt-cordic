# SPDX-FileCopyrightText: © 2026 Tin Nguyen
# SPDX-License-Identifier: Apache-2.0
"""Render a short demo tune with the bit-exact model: python model/make_demo.py"""
import pathlib
import struct
import wave

from cordic_synth import FS, Synth

# (title, ratio, depth, sustain)
PATCHES = [("sine", 0, 0, 1), ("electric piano", 0, 2, 0), ("reed", 1, 2, 1), ("bell", 3, 3, 0)]
TUNE = [(0, 2), (4, 2), (7, 2), (12, 2), (7, 2), (4, 2), (0, 2)]  # (note, octave)

out = []
synth = Synth()
for _, ratio, depth, sustain in PATCHES:
    for k, (note, octave) in enumerate(TUNE):
        hold = 1.0 if k == len(TUNE) - 1 else 0.22
        for gate, seconds in ((True, hold), (False, 0.06 if hold < 1 else 0.3)):
            for _ in range(int(seconds * FS)):
                s = synth.step(note, octave, gate, sustain, ratio, depth)
                out.append((s - 2048) * 12)

path = pathlib.Path(__file__).with_name("demo.wav")
with wave.open(str(path), "wb") as w:
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(round(FS))
    w.writeframes(struct.pack(f"<{len(out)}h", *out))
print(f"wrote {path} ({len(out) / FS:.1f} s)")
