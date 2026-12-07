#!/usr/bin/env bash
# one labelled transfer per mode -> sim/spi_modeN.vcd -> docs/spi_modeN.png
cd "$(dirname "$0")/.."; mkdir -p sim docs
iverilog -g2012 -o sim/tb_wave.vvp rtl/spi_master.v rtl/spi_slave.v tb/tb_spi.sv
for m in 0 1 2 3; do vvp sim/tb_wave.vvp +wave=$m | grep waveform; done
python3 scripts/waves.py
