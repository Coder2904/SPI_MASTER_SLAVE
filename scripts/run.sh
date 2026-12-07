#!/usr/bin/env bash
# Usage: scripts/run.sh [iverilog|verilator] [-- extra plusargs]   (default iverilog)
# Env: WIDTH, CLK_DIV, SEED, N_RANDOM
set -e
cd "$(dirname "$0")/.."
SIM=${1:-iverilog}; mkdir -p sim
W=${WIDTH:-8}; D=${CLK_DIV:-4}; S=${SEED:-1}; N=${N_RANDOM:-1500}
RTL="${RTL_M:-rtl/spi_master.v} ${RTL_S:-rtl/spi_slave.v}"
if [ "$SIM" = iverilog ]; then
  iverilog -g2012 -P tb.WIDTH=$W -P tb.CLK_DIV=$D -P tb.N_RANDOM=$N -o sim/tb_${W}_${D}.vvp $RTL tb/tb_spi.sv
  vvp sim/tb_${W}_${D}.vvp +seed=$S
else
  verilator --binary --timing -Wno-fatal -Wno-WIDTH -Wno-UNUSED -Wno-DECLFILENAME -Wno-INITIALDLY \
    -Wno-MULTIDRIVEN -Wno-CASEINCOMPLETE -Wno-BLKLOOPINIT -Wno-STMTDLY -Wno-PINCONNECTEMPTY -Wno-SYNCASYNCNET \
    -GWIDTH=$W -GCLK_DIV=$D -GN_RANDOM=$N --top-module tb -Mdir sim/obj_${W}_${D} $RTL tb/tb_spi.sv >/dev/null
  ./sim/obj_${W}_${D}/Vtb +seed=$S
fi
