# Bug log

| Block | Symptom | Root cause | Fix |
|---|---|---|---|
| GPIO | `SET` with all strobes low changed `DATA` from `0x12345678` to `0xffffffff` | `SET` and `CLR` ignored the byte mask | Mask the write data before the OR/AND |
| GPIO | A write to `0x100` returned `OKAY` | Only the low 8 address bits were decoded | Decode the full address width |
| Bridge | `PSTRB` was not zero during an APB read | The last write strobe was reused in every state | Drive `PSTRB` only in the write states |
| APB memory | A write that stopped after `SETUP` still changed memory | The store did not wait for the handshake | Store only when `PSEL && PENABLE && PREADY` |
| AXI4-Lite slave | A write to `0x10` returned `SLVERR` but changed register 0 | The write enable ignored the address check | Gate the write with the address check |
| AXI4-Lite slave | Address `0x02` was accepted as register 0 | Alignment was not checked | Check the whole address |

One assertion was also wrong: it compared the `SETUP` address with the idle cycle before it, so a legal transfer failed. It now compares `SETUP` with the following `ACCESS`.
