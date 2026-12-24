# Register Map

Base address is `0x00`. All registers are 32-bit word-aligned.

| Offset | Name | Access | Reset | Description |
|---:|---|---|---:|---|
| `0x00` | `DATA` | RW | `0x0000_0000` | GPIO output data shadow; no external input sampling |
| `0x04` | `DIR` | RW | `0x0000_0000` | Direction bit, 1 = output |
| `0x08` | `SET` | WO | `0x0000_0000` | Write 1 to set matching `DATA` bits |
| `0x0C` | `CLR` | WO | `0x0000_0000` | Write 1 to clear matching `DATA` bits |

Invalid offsets return APB error (`PSLVERR=1`).

The full address width is decoded, so `0x100` is not an alias of `0x00`, and unaligned addresses are errors. `PSTRB` selects bytes for every register; an all-zero strobe changes nothing. `SET` and `CLR` read as zero.
