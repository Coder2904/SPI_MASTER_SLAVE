#!/usr/bin/env bash
# WIDTH x CLK_DIV sweep on Icarus (and Verilator when VERILATOR=1)
cd "$(dirname "$0")/.."
fail=0
printf "%-6s %-7s %-10s %s\n" WIDTH CLK_DIV checks result
for W in 4 8 16 32; do for D in 1 2 4 7; do
  out=$(WIDTH=$W CLK_DIV=$D N_RANDOM=400 scripts/run.sh iverilog 2>&1)
  c=$(echo "$out" | awk '/checks executed/{print $4}'); r=PASS
  echo "$out" | grep -q "ALL TESTS PASSED" || { r=FAIL; fail=1; }
  printf "%-6s %-7s %-10s %s\n" $W $D "$c" $r
  if [ "$VERILATOR" = 1 ]; then
    out=$(WIDTH=$W CLK_DIV=$D N_RANDOM=400 scripts/run.sh verilator 2>&1)
    echo "$out" | grep -q "ALL TESTS PASSED" || { echo "   verilator FAIL"; fail=1; }
  fi
done; done
exit $fail
