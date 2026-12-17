## How it works

This project is a two-operator FM synthesizer built around a single CORDIC unit, which computes sines using only shifts and adds. To fit in one tile, it works on one bit at a time. Switched into reverse, the same unit measures the angle of an (X, Y) vector.

**Synth mode.** The chip produces one sample every 512 clocks (48.8 kHz at 25 MHz):

1. A 20-bit phase accumulator advances by an amount set by the note and octave.
2. CORDIC computes the modulator: a sine at 1, 2, 3 or 3.5 times the note frequency.
3. The modulator shifts the phase of a second CORDIC pass, the carrier, which is the sound you hear.
4. A first-order sigma-delta DAC turns the sample into a 1-bit stream on `uio[7]`.

The envelope sets the starting vector length of both passes, so it controls volume and brightness without a multiplier.

**Angle mode.** CORDIC rotates the input vector onto the X axis and reports the angle it turned through, to within 1/256 of a turn for vectors at least 16 units long.

A bit-exact Python model is in `model/cordic_synth.py`.

## How to test

Set the clock to 25 MHz and reset the chip.

**Play a note:** set all `uio` inputs low, set `ui` to `0b11101001` (A4, gate and sustain on) and listen on `uio[7]` for 440 Hz. `uo` shows the top 8 bits of each sample, where 128 is the midpoint.

| Pins | Function |
|---|---|
| `ui[3:0]` | Note: 0 = C, 1 = C#, ... 11 = B, 12-15 = C to D# of the next octave |
| `ui[5:4]` | Octave: 0 starts at C2 (65 Hz), 3 starts at C5 (523 Hz) |
| `ui[6]` | Gate: high plays the note, low releases it |
| `ui[7]` | Sustain: high holds the note at full volume, low lets it fade like a bell or piano |
| `uio[1:0]` | Modulator ratio: 1, 2, 3 or 3.5 |
| `uio[3:2]` | FM depth: 0 = pure sine, 3 = brightest |

Try ratio 0 with depth 2 for an electric piano, or ratio 3 with depth 3 for a bell, both with sustain low.

**Measure an angle:** set `uio[4]` high and wait 600 clocks for the current sample to finish, then:

1. Put signed 8-bit X on `ui` and raise `uio[5]` for at least 20 clocks, then lower it.
2. Put signed 8-bit Y on `ui` and raise `uio[6]` for at least 20 clocks, then lower it.
3. Wait 240 clocks (about 10 µs) after raising `uio[6]`, then read the angle from `uo`. 256 is one full turn, so 64 is 90 degrees.

Keep the data steady while its load pin is high, and load X again before every measurement. The angle of (0, 0) is meaningless.

## External hardware

An audio amplifier with a low-pass filter on `uio[7]`, such as the Tiny Tapeout Audio Pmod. For a simple test, use a 1 kOhm resistor and 10 nF capacitor (about 16 kHz cutoff) into a powered speaker's line input, with a series capacitor to block DC.

Angle mode needs a microcontroller to supply X and Y, for example from a magnetic sine/cosine sensor read through an ADC.
