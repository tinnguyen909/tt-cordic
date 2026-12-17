# SPDX-FileCopyrightText: © 2026 Tin Nguyen
# SPDX-License-Identifier: Apache-2.0
"""Bit-exact Python model of the CORDIC FM synthesizer (see src/project.v).

Everything here uses plain integers and mirrors the hardware one to one, so the
cocotb tests can compare the chip against it sample by sample.
"""
import math

CLK_HZ = 25_000_000
CLKS_PER_SAMPLE = 512
FS = CLK_HZ / CLKS_PER_SAMPLE  # 48828.125 Hz

W = 14        # width of x, y and z; z is an angle where 2**14 is one full turn
N_ITER = 12   # CORDIC iterations
P_BITS = 20   # phase accumulator width; it runs at HALF the note frequency

ATAN = [round(math.atan(2.0**-i) / (2 * math.pi) * 2**W) for i in range(N_ITER)]
GAIN = math.prod(math.sqrt(1 + 4.0**-i) for i in range(N_ITER))  # ~1.6468

NOTE_NAMES = "C C# D D# E F F# G G# A A# B".split()
# Increments for the top octave, C5 (523.25 Hz) to D#6. Lower octaves shift right.
NOTE_INC = [round(440 * 2 ** ((n + 3) / 12) / 2 / FS * 2**P_BITS) for n in range(16)]


def wrap(v, bits=W):
    """Interpret the low `bits` bits of v as a two's-complement number."""
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def cordic(x, y, z, vectoring):
    for i in range(N_ITER):
        positive = y < 0 if vectoring else z >= 0
        d = 1 if positive else -1
        x, y, z = (wrap(x - d * (y >> i)), wrap(y + d * (x >> i)), wrap(z - d * ATAN[i]))
    return x, y, z


def rotate(x0, angle):
    """x0 * GAIN * sin(angle), for any 14-bit angle."""
    z = wrap(angle)
    if ((z >> 13) ^ (z >> 12)) & 1:  # outside +-90 degrees: turn by 180 first
        z = wrap(z + (1 << 13))
        if x0:
            x0 = ~x0
    return cordic(x0, 0, z, False)[1]


def angle8(x, y):
    """Angle of the signed 8-bit vector (x, y), where 256 is one full turn."""
    x, y, z = x << 4, y << 4, 32  # 32 = half an output step, for rounding
    if x < 0:
        x, y, z = ~x, ~y, wrap(z + (1 << 13))
    return (cordic(x, y, z, True)[2] >> 6) & 0xFF


class Synth:
    def __init__(self):
        self.phase = self.env = self.pre = 0
        self.attack = self.gate_prev = False

    def step(self, note=9, octave=2, gate=True, sustain=False, ratio=0, depth=0):
        """Advance one sample; returns the 12-bit offset-binary DAC value."""
        if gate and not self.gate_prev:
            self.attack = True
        if not gate:
            self.attack = False
        self.gate_prev = gate

        p = self.phase
        p1, p2, p4, p8 = p >> 6, p >> 5, p >> 4, p >> 3  # multiples of the half-rate phase
        mod_angle = [p2, p8 - p4, p8 - p2, p8 - p1][ratio]
        mod = rotate((self.env << (depth + 1)) if depth else 0, mod_angle)
        y = rotate(self.env << 4, p2 + (mod << 1))

        self.phase = (p + (NOTE_INC[note] >> (3 - octave))) & ((1 << P_BITS) - 1)
        self._envelope(gate, sustain)
        return (y >> 2) + 2048

    def _envelope(self, gate, sustain):
        # Halving the decay rate each time the level halves approximates an exponential.
        e = self.env
        bits = (7 if gate else 4) + (0 if e >= 128 else 1 if e >= 64 else 2 if e >= 32 else 3)
        tick = self.pre & ((1 << bits) - 1) == 0
        if self.attack:
            if e == 255:
                self.attack = False
            else:
                self.env += 1
        elif e and tick and not (gate and sustain):
            self.env -= 1
        self.pre = (self.pre + 1) & 1023


def note_hz(note, octave):
    return 440 * 2 ** ((note + 3) / 12) / 2 ** (3 - octave)


if __name__ == "__main__":
    print("ATAN     =", ATAN)
    print("NOTE_INC =", NOTE_INC)
    print("GAIN     =", GAIN)
