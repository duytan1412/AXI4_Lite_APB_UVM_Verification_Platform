# Register Map

Base address is `0x00`. All registers are 32-bit word-aligned.

| Offset | Name | Access | Reset | Description |
|---:|---|---|---:|---|
| `0x00` | `DATA` | RW | `0x0000_0000` | GPIO output data shadow; no external input sampling |
| `0x04` | `DIR` | RW | `0x0000_0000` | Direction bit, 1 = output |
| `0x08` | `SET` | WO | `0x0000_0000` | Write 1 to set matching `DATA` bits |
| `0x0C` | `CLR` | WO | `0x0000_0000` | Write 1 to clear matching `DATA` bits |

Invalid offsets return APB error (`PSLVERR=1`).

The complete configured address width is decoded; `0x100` must not alias `0x00` when ADDR_WIDTH is 12. Unaligned accesses are errors. PSTRB qualifies each byte of DATA, DIR, SET and CLR writes; an all-zero strobe changes no state. SET/CLR reads return zero. Reads drive PSTRB=0. Invalid writes change neither DATA nor DIR. The verified profile is DATA_WIDTH=32, ADDR_WIDTH=12; other parameter combinations are not covered by this run.

`axi_gpio_control` exposes data and direction separately. A later board wrapper must implement physical I/O buffers, input synchronization and constraints; the current design neither drives actual pads nor samples switches/sensors.
