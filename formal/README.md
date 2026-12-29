# Formal proof of the bridge

Simulation shows that the tested cases work. The proof covers all of them: every address, data word and strobe, every wait pattern of up to seven cycles, and a reset at any clock edge.

| Check | Result |
|---|---|
| 26 assertions in [`bridge_formal.sv`](bridge_formal.sv) | Proved for any number of cycles (`abc pdr`) |
| 3 cover points | Reached, so the assumptions do not block real traffic |
| Path from an input to an output without a flip-flop | None |
| 9 faults put into the RTL on purpose | 9 of 9 caught by the intended check |

The assertions cover:

- **Order:** one transaction at a time, one APB transfer for each accepted request, no response before that transfer ends.
- **Data:** address, write data, strobes, read data and error response cross the bridge unchanged.
- **Protocol:** `SETUP` lasts one cycle, `ACCESS` holds until `PREADY`, and payloads stay stable while they wait. `PSTRB` is zero on reads.
- **Progress:** an idle bridge accepts a request within two cycles, and the APB transfer ends once the peripheral is ready.

A write wins when a write and a read arrive together, so a master that never pauses its writes can hold off its reads.

One of the nine faults is a real bug from the [bug log](../docs/bug_log.md): `READY` driven directly from `VALID`. It obeys every clocked rule, so only the path check finds it.

```bash
python formal/run_formal.py --output out/formal
```

Tools: Yosys, SymbiYosys, ABC and Yices, all in [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build).
