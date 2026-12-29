# APB memory

256 × 32-bit APB slave with a registered `PREADY`. Unaligned and out-of-range addresses return `PSLVERR` and never change memory.

![A write that stops after SETUP](../../docs/apb_memory_waveforms.svg)

The testbench keeps its own copy of the memory and checks every read, all 256 words after reset, back-to-back and aborted transfers, and that the RTL stores data exactly once per completed write.

```bash
python scripts/run_portable.py --output out
```

| Icarus Verilog 13.0 | |
|---|---:|
| Transfers | 408 |
| Checks | 2,789 |
| Write commits | 73 |
| Injected faults caught (wrong data, early store, double store) | 3 of 3 |
