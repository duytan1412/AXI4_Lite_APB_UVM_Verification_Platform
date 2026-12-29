# AXI4-Lite register slave

Four 32-bit registers with byte strobes. `AW` and `W` may arrive in either order. Unaligned and out-of-range addresses return `SLVERR` and change nothing.

![A write outside the register map](../../docs/axi4_lite_slave_waveforms.svg)

The testbench checks all 16 strobe masks on every register, both channel orders, stalled `B` and `R`, and a read and write to the same register in the same cycle (the read returns the old value).

```bash
python scripts/run_portable.py --output out
```

| Icarus Verilog 13.0 | |
|---|---:|
| Writes / reads | 191 / 133 |
| Checks | 1,201 |
| Same-register collisions | 12 |
| Injected faults caught | 1 of 1 |
