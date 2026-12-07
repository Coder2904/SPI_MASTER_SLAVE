#!/usr/bin/env python3
"""Mutation test: inject one bug at a time into the RTL; the testbench must FAIL for every mutant."""
import os, subprocess, sys, shutil
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
M = open(f"{root}/rtl/spi_master.v").read(); S = open(f"{root}/rtl/spi_slave.v").read()
mut = [
 ("M01","master","CPHA ignored (always 0)","cpha_q   <= cpha;","cpha_q   <= 1'b0;"),
 ("M02","master","CPOL ignored for idle level","S_IDLE: begin\n                sclk <= cpol;","S_IDLE: begin\n                sclk <= 1'b0;"),
 ("M03","master","sample/launch roles swapped (CPHA=0 samples on trailing)","if (!cpha_q) rx_shift <= {rx_shift[WIDTH-2:0], miso};   // CPHA=0: sample","if (cpha_q) rx_shift <= {rx_shift[WIDTH-2:0], miso};   // CPHA=0: sample"),
 ("M04","master","LSB sent first","mosi   <= load_data[WIDTH-1];","mosi   <= load_data[0];"),
 ("M05","master","cs_n rises together with last edge","if (edge_cnt == 2*WIDTH - 1) state <= S_HOLD;","if (edge_cnt == 2*WIDTH - 1) begin state <= S_HOLD; cs_n <= 1'b1; end"),
 ("M06","master","setup time skipped (first edge 1/2 period after cs_n)","S_SETUP: if (tick) state <= S_XFER;","S_SETUP: state <= S_XFER;"),
 ("M07","master","live tx_data used instead of latched copy","tx_frame[WIDTH-1-tx_idx]","tx_data[WIDTH-1-tx_idx]"),
 ("M08","master","start-while-busy dropped","pend      <= 1'b1;","pend      <= 1'b0;"),
 ("M09","master","busy low during GAP","assign busy = (state != S_IDLE);","assign busy = (state != S_IDLE && state != S_GAP);"),
 ("M10","master","one sclk edge too few","if (edge_cnt == 2*WIDTH - 1) state <= S_HOLD;","if (edge_cnt == 2*WIDTH - 2) state <= S_HOLD;"),
 ("M11","master","rx_data never captured","rx_data <= rx_shift;","rx_data <= rx_data;"),
 ("M12","master","pending start uses live tx_data","wire [WIDTH-1:0] load_data = pend ? pend_data : tx_data;","wire [WIDTH-1:0] load_data = tx_data;"),
 ("M13","master","no HOLD time before cs_n rises","S_HOLD: if (tick) begin","S_HOLD: begin"),
 ("S01","slave","samp_clk ignores CPHA","sclk ^ cpol ^ cpha;","sclk ^ cpol;"),
 ("S02","slave","samp_clk ignores CPOL","sclk ^ cpol ^ cpha;","sclk ^ cpha;"),
 ("S03","slave","cs_n does not clear frame counters (partial byte kept)","wire frame_rst = rst | cs_n;","wire frame_rst = rst;"),
 ("S04","slave","rx_data latched one bit early","rbit == WIDTH - 1) begin","rbit == WIDTH - 2) begin"),
 ("S05","slave","live tx_data shifted out","tx_hold[WIDTH-1-tidx]","tx_data[WIDTH-1-tidx]"),
 ("S06","slave","MISO index off by one for CPHA=1","tcnt - 1'b1) : tcnt;","tcnt) : tcnt;"),
 ("S07","slave","data_valid high on partial byte","assign data_valid = (set_tog != snap);","assign data_valid = (set_tog != snap) || (rbit != 0);"),
 ("S08","slave","data_valid snapshot never refreshed","else     snap <= set_tog;","else     snap <= snap;"),
 ("S09","slave","extra edges not ignored (counter wraps)","end else if (rbit != WIDTH) begin","end else begin"),
 ("S10","slave","rx_data published without last bit","rx_data <= {rx_sh[WIDTH-2:0], mosi};","rx_data <= rx_sh;"),
 ("S11","slave","tx_data latched live (not at cs_n fall)","else     tx_hold <= tx_data;","else     tx_hold <= tx_data; // live below\n    end\n    always @(tx_data) if (!cs_n) begin tx_hold <= tx_data;"),
]
EXCLUDED = ["M14 (master latches cpol/cpha per frame): the contract says mode is stable from start to done, and the slave uses the live mode, so a mid-frame mode change is outside the spec; the latch is defence-in-depth and is an equivalent mutant under the contract"]
os.makedirs(f"{root}/sim/mut", exist_ok=True)
env = dict(os.environ); env["N_RANDOM"] = "300"
base = subprocess.run([f"{root}/scripts/run.sh","iverilog"],capture_output=True,text=True,env=env).stdout
assert "ALL TESTS PASSED" in base, "baseline must pass"
caught = 0
print(f"{'id':4} {'killed':7} description / first failing message")
for mid, which, desc, old, new in mut:
    src = M if which == "master" else S
    if src.count(old) < 1: print(f"{mid}  PATTERN NOT FOUND: {old!r}"); sys.exit(2)
    out = src.replace(old, new)
    fm, fs = f"{root}/sim/mut/{mid}_m.v", f"{root}/sim/mut/{mid}_s.v"
    open(fm,"w").write(out if which=="master" else M); open(fs,"w").write(out if which=="slave" else S)
    e = dict(env, RTL_M=fm, RTL_S=fs)
    try:
        r = subprocess.run([f"{root}/scripts/run.sh","iverilog"],capture_output=True,text=True,env=e,timeout=300)
        o = r.stdout + r.stderr
    except subprocess.TimeoutExpired: o = "TIMEOUT [TB-CHECK FAIL]"
    killed = "ALL TESTS PASSED" not in o
    first = next((l.strip() for l in o.splitlines() if "FAIL" in l or "rror" in l), "-")
    caught += killed
    print(f"{mid:4} {'YES' if killed else 'NO  <<<':7} {desc}  ::  {first[:90]}")
print("excluded (equivalent under the documented contract):", *EXCLUDED, sep="\n  ")
print(f"\nmutants killed: {caught}/{len(mut)}")
sys.exit(0 if caught == len(mut) else 1)
