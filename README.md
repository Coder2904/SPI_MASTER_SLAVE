# SPI Master / Slave: runtime CPOL/CPHA, all four modes

![Verilog-2001](https://img.shields.io/badge/RTL-Verilog--2001-blue)
![Simulators](https://img.shields.io/badge/sim-Icarus%20%7C%20Verilator-informational)
![Tests](https://img.shields.io/badge/tests-726%2C549%20checks%2C%200%20errors-brightgreen)
![Mutation](https://img.shields.io/badge/mutation%20testing-24%2F24%20killed-brightgreen)

A synthesisable, full-duplex, MSB-first SPI **master** and **clock-slave** in plain Verilog-2001.
`CPOL` and `CPHA` are **runtime inputs**, so one compiled instance runs SPI modes 0, 1, 2 and 3 with no reset or re-synthesis between them.

The verification is the other half of the project: a self-checking testbench with an independent protocol monitor, abort and reset tests, 1500 constrained-random frames, a parameter sweep, and mutation testing in which every injected bug is caught.

---

## Features

- **All four SPI modes on one instance**: mode can change between frames at run time.
- **Parameterised**: `WIDTH` (bits per frame, >= 2) and `CLK_DIV` (clk cycles per half sclk period, >= 1).
- **Glitch-free sclk**: a registered output driven from `clk`; the master has a single clock domain.
- **Back-to-back frames**: one pending `start` is remembered while busy, so frames chain with only the guaranteed `cs_n` high time between them.
- **Latched TX data**: changing `tx_data` mid-frame never corrupts the byte in flight (master and slave).
- **True clock-slave**: the slave has no system clock; it is timed only by `sclk` and `cs_n`.
- **Clean abort handling**: if `cs_n` rises mid-frame the slave discards the partial byte; `rx_data` is untouched and `data_valid` never rises.
- **Lint and synthesis clean**: Verilator `-Wall` clean, Yosys generic synthesis with no latches.

## Repository layout

```
.
├── rtl/
│   ├── spi_master.v      # clock divider + 5-state FSM + shift logic
│   └── spi_slave.v       # clock-less slave, timed by sclk / cs_n only
├── tb/
│   └── tb_spi.sv         # self-checking testbench (T0..T10, monitor, bit-bang bench)
├── scripts/
│   ├── run.sh            # build + run one configuration (iverilog | verilator)
│   ├── sweep.sh          # WIDTH x CLK_DIV regression sweep
│   ├── mutate.py         # mutation testing (24 injected bugs)
│   ├── waves.sh          # dump VCDs and render PNGs
│   └── waves.py          # VCD -> PNG renderer (matplotlib)
├── sim/                  # logs and VCDs (run output)
└── docs/
    ├── Documentation.pdf # full design + verification documentation
    └── spi_mode0..3.png  # one waveform per mode
```

## Quick start

**Requirements:** Icarus Verilog (with `-g2012` support), optionally Verilator 5+ (for `--binary --timing`), Python 3 with `matplotlib` (waveform PNGs only), Yosys (optional, synthesis check).

```bash
# Run the full testbench with defaults (WIDTH=8, CLK_DIV=4, seed=1)
scripts/run.sh                    # Icarus Verilog
scripts/run.sh verilator          # Verilator

# Other configuration / seed
WIDTH=16 CLK_DIV=2 SEED=7 scripts/run.sh

# WIDTH {4,8,16,32} x CLK_DIV {1,2,4,7} regression
scripts/sweep.sh                  # VERILATOR=1 scripts/sweep.sh to run both simulators

# Mutation testing: inject 24 bugs, the testbench must fail on every one
python3 scripts/mutate.py

# Regenerate waveforms (sim/spi_modeN.vcd -> docs/spi_modeN.png)
scripts/waves.sh
```

A passing run ends with:

```
 checks executed : 726549
 errors          : 0
 RESULT: ALL TESTS PASSED
```

## Usage example

```verilog
spi_master #(.WIDTH(8), .CLK_DIV(4)) u_master (
    .clk(clk), .rst(rst),
    .start(start), .cpol(cpol), .cpha(cpha),
    .tx_data(tx_data), .rx_data(rx_data),
    .busy(busy), .done(done),
    .sclk(sclk), .mosi(mosi), .miso(miso), .cs_n(cs_n)
);

spi_slave #(.WIDTH(8)) u_slave (
    .rst(rst), .sclk(sclk), .cpol(cpol), .cpha(cpha),
    .mosi(mosi), .miso(miso), .cs_n(cs_n),
    .rx_data(s_rx), .tx_data(s_tx), .data_valid(s_valid)
);
```

To transfer a word: set `cpol`/`cpha` and `tx_data`, pulse `start` for one `clk`, wait for the `done` pulse, then read `rx_data`.

`f_sclk = f_clk / (2 * CLK_DIV)`

## SPI mode reference

| Mode | CPOL | CPHA | sclk idle | Sample edge | Shift (launch) edge |
|:---:|:---:|:---:|:---:|:---:|:---:|
| 0 | 0 | 0 | low  | rising  | falling |
| 1 | 0 | 1 | low  | falling | rising  |
| 2 | 1 | 0 | high | falling | rising  |
| 3 | 1 | 1 | high | rising  | falling |

Compact rule: **sample on the rising edge when CPOL == CPHA**.

## Waveforms

Master sends `0xA5`, slave sends `0x33`.

| Mode 0 | Mode 1 |
|:---:|:---:|
| ![mode 0](docs/spi_mode0.png) | ![mode 1](docs/spi_mode1.png) |
| **Mode 2** | **Mode 3** |
| ![mode 2](docs/spi_mode2.png) | ![mode 3](docs/spi_mode3.png) |

## Frame timing (D = `CLK_DIV`)

```
cs_n falls --(2D clk)--> edge 1 ... edge 2*WIDTH --(D clk)--> cs_n rises --(D clk)--> done
```

`cs_n` is low for exactly `(2*WIDTH + 2) * D` clk cycles. From `start` accepted to the `done` pulse is `(2*WIDTH + 3) * D` cycles (76 for the defaults).

## Verification summary

|                     Item                  |       Results         |
|-------------------------------------------|-----------------------|
| Directed + random tests (T0..T10)         |     all pass          |
| Checks executed (default config, seed 1)  | 726,549, 0 errors     |
| Frames per mode (0 / 1 / 2 / 3)           | 491 / 527 / 513 / 545 |
| Abrupt-`cs_n` aborts                      | 64 (every edge count, every mode) |
| Parameter sweep WIDTH x CLK_DIV           | 16 / 16 pass          |
| Mutation testing                          | 24 / 24 mutants killed |
| Simulators                                | Icarus Verilog and Verilator |
| Lint / synthesis                          | Verilator `-Wall` clean; Yosys: master 105          cells,slave 28 cells, no latches |

See [`docs/Documentation.pdf`](docs/Documentation.pdf). for the architecture rationale, the test plan, the bug log and the full verification method.

## Design notes and limitations

- The slave has two extra inputs, `cpol` and `cpha`. A clock-slave cannot infer the mode from the wires, so it must be told (strapped or set by firmware). They must not change during a frame.
- Slave logic runs on `sclk`/`cs_n`, asynchronous to any system clock. A host reading `rx_data` / `data_valid` needs a 2-flop synchroniser.
- One word per `cs_n` frame, single slave select, `MISO` driven low (not tri-stated) when `cs_n` is high.
- Slave timing is validated in zero-delay RTL simulation only; real silicon limits `sclk` by the slave's sclk-to-MISO delay.

## Documentation

Full documentation: [`docs/Documentation.pdf`](docs/Documentation.pdf).

