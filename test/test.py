# SPDX-FileCopyrightText: © 2026 Tin Nguyen
# SPDX-License-Identifier: Apache-2.0
"""Every output is compared with the bit-exact model in model/cordic_synth.py.

Only top-level pins are used, so the same tests run on the gate-level netlist.
"""
import math
import pathlib
import random
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, FallingEdge

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "model"))
from cordic_synth import CLKS_PER_SAMPLE, FS, Synth, angle8, note_hz  # noqa: E402


async def reset(dut):
    cocotb.start_soon(Clock(dut.clk, 40, unit="ns").start())  # 25 MHz
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    await FallingEdge(dut.clk)
    dut.rst_n.value = 1


def set_synth(dut, note=9, octave=2, gate=True, sustain=False, ratio=0, depth=0):
    dut.ui_in.value = note | octave << 4 | gate << 6 | sustain << 7
    dut.uio_in.value = ratio | depth << 2


async def first_sample(dut):
    """After reset, go to just after sample 0 appears.

    Pins changed here, or after each next_sample(), apply to the whole next sample.
    """
    await ClockCycles(dut.clk, 500)
    await FallingEdge(dut.clk)


async def next_sample(dut):
    await ClockCycles(dut.clk, CLKS_PER_SAMPLE)
    await FallingEdge(dut.clk)


@cocotb.test()
async def test_reset_and_silence(dut):
    await reset(dut)
    await first_sample(dut)
    assert dut.uio_oe.value == 0x80
    for _ in range(5):
        await next_sample(dut)
        assert dut.uo_out.value == 0x80  # mid-scale


@cocotb.test()
async def test_synth_matches_model(dut):
    """Random notes and patches, checked against the model on every sample."""
    rng = random.Random(1)
    await reset(dut)
    await first_sample(dut)
    model = Synth()
    model.step(note=0, octave=0, gate=False)  # sample 0 ran with all pins low
    patches = [(r, d) for r in range(4) for d in range(4)]
    for k, (ratio, depth) in enumerate(patches):
        cfg = dict(note=k, octave=rng.randrange(4), sustain=bool(k & 1), ratio=ratio, depth=depth)
        # One patch is held long enough to reach full volume and start decaying.
        held = 550 if k == 14 else rng.randrange(40, 100)
        for gate, samples in ((True, held), (False, rng.randrange(5, 40))):
            set_synth(dut, gate=gate, **cfg)
            for n in range(samples):
                await next_sample(dut)
                want = model.step(gate=gate, **cfg) >> 4
                got = int(dut.uo_out.value)
                assert got == want, f"{cfg} gate={gate} sample {n}: got {got}, want {want}"


@cocotb.test()
async def test_envelope_decay(dut):
    """A released note decays to exact silence."""
    await reset(dut)
    await first_sample(dut)
    model = Synth()
    model.step(note=0, octave=0, gate=False)
    set_synth(dut, gate=True)
    for _ in range(10):
        await next_sample(dut)
        assert int(dut.uo_out.value) == model.step(gate=True) >> 4
    set_synth(dut, gate=False)
    while model.env:
        await next_sample(dut)
        assert int(dut.uo_out.value) == model.step(gate=False) >> 4
    for _ in range(3):
        await next_sample(dut)
        model.step(gate=False)
    assert dut.uo_out.value == 0x80


@cocotb.test()
async def test_dac_pitch(dut):
    """Recover the tone from the 1-bit DAC pin and check its frequency and size."""
    await reset(dut)
    await first_sample(dut)
    set_synth(dut, note=9, octave=3, gate=True, sustain=True)  # A5
    for _ in range(260):
        await next_sample(dut)
    ones = []
    for _ in range(555):  # ten periods of 880 Hz
        total = 0
        for _ in range(CLKS_PER_SAMPLE):
            await FallingEdge(dut.clk)
            total += int(dut.uio_out.value) >> 7
        ones.append(total / CLKS_PER_SAMPLE * 2 - 1)

    def level(hz):
        c = sum(v * math.cos(2 * math.pi * hz * n / FS) for n, v in enumerate(ones))
        s = sum(v * math.sin(2 * math.pi * hz * n / FS) for n, v in enumerate(ones))
        return 2 * math.hypot(c, s) / len(ones)

    f = note_hz(9, 3)
    assert abs(level(f) - 0.82) < 0.02, level(f)
    for other in (f * 0.8, f * 1.2, f * 2, f * 3):
        assert level(other) < 0.01, (other, level(other))


async def measure_angle(dut, x, y):
    dut.ui_in.value = x & 0xFF
    dut.uio_in.value = 0x30  # angle mode, load X
    await ClockCycles(dut.clk, 20)
    dut.uio_in.value = 0x10
    await ClockCycles(dut.clk, 4)
    dut.ui_in.value = y & 0xFF
    dut.uio_in.value = 0x50  # angle mode, load Y and start
    await ClockCycles(dut.clk, 20)
    dut.uio_in.value = 0x10
    dut.ui_in.value = random.randrange(256)  # no longer needed
    await ClockCycles(dut.clk, 220)
    await FallingEdge(dut.clk)
    return int(dut.uo_out.value)


@cocotb.test()
async def test_angle_mode(dut):
    rng = random.Random(2)
    await reset(dut)
    dut.uio_in.value = 0x10
    await ClockCycles(dut.clk, 600)
    vectors = [(100, 0), (0, 100), (-100, 0), (0, -100), (127, 127), (-128, -128), (-128, 127)]
    vectors += [(rng.randrange(-128, 128), rng.randrange(-128, 128)) for _ in range(300)]
    for x, y in vectors:
        got = await measure_angle(dut, x, y)
        assert got == angle8(x, y), (x, y, got)
        if math.hypot(x, y) >= 16:
            ideal = math.atan2(y, x) / (2 * math.pi) * 256
            assert abs((got - ideal + 128) % 256 - 128) <= 1, (x, y, got, ideal)
    # The result holds, and synth mode still works afterwards.
    held = int(dut.uo_out.value)
    await ClockCycles(dut.clk, 2000)
    assert int(dut.uo_out.value) == held
    set_synth(dut, gate=False)
    await ClockCycles(dut.clk, 1200)
    assert dut.uo_out.value == 0x80


@cocotb.test()
async def test_mode_switch_keeps_pitch(dut):
    """Leaving and re-entering synth mode at any moment must not detune the note."""
    rng = random.Random(3)
    await reset(dut)
    await first_sample(dut)
    set_synth(dut, note=9, octave=3, sustain=True)  # A5
    for _ in range(40):
        await next_sample(dut)
    for _ in range(6):
        await ClockCycles(dut.clk, rng.randrange(1, 512))
        dut.uio_in.value = 0x10
        await ClockCycles(dut.clk, rng.randrange(600, 1100))
        if rng.random() < 0.7:  # leave while a measurement is still running
            dut.uio_in.value = 0x50
            await ClockCycles(dut.clk, rng.randrange(5, 260))
        set_synth(dut, note=9, octave=3, sustain=True)
        await ClockCycles(dut.clk, 1100)
        rises = []
        previous = 255
        for n in range(230):
            await next_sample(dut)
            value = int(dut.uo_out.value)
            if previous < 128 <= value:
                rises.append(n)
            previous = value
        period = (rises[-1] - rises[0]) / (len(rises) - 1)
        assert abs(period - FS / note_hz(9, 3)) < 0.5, (period, rises)
