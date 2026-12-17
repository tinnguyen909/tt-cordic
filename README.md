# CORDIC FM Synthesizer for Tiny Tapeout

An FM synthesizer and angle sensor that share one multiplier-free CORDIC unit, targeting one tile on the Tiny Tapeout IHP 27a shuttle (`ihp-sg13cmos5l`).

- [How it works, pinout and how to test](docs/info.md)
- [Verilog](src/project.v)
- [Bit-exact Python model](model/cordic_synth.py)

## Run the tests

Needs Icarus Verilog and Python. On Windows, use Python from python.org or uv; the Microsoft Store version can't be loaded by the simulator.

```
pip install -r test/requirements.txt
python test/run.py
```

To see waveforms, record one test and open it in GTKWave:

```
python test/run.py test_dac_pitch --waves
gtkwave test/tb.fst test/synth.gtkw
```

On Linux, `make` in `test/` also works, and is what CI uses.

## Hear it

`python model/make_demo.py` renders a short tune to `model/demo.wav`.

## License

Source files are Apache 2.0 where marked (see [LICENSE-APACHE](LICENSE-APACHE)); this covers the parts based on the [Tiny Tapeout Verilog template](https://github.com/TinyTapeout/ttihp-verilog-template). Everything else is [MIT](LICENSE).
