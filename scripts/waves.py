#!/usr/bin/env python3
"""Render docs/spi_modeN.png from sim/spi_modeN.vcd (made by tb +wave=N). Marks SAMPLE edges (v) and SHIFT edges (^)."""
import sys, os, re
import matplotlib; matplotlib.use("Agg")
import matplotlib.pyplot as plt
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIG = ["cs_n","sclk","mosi","miso","busy","done"]
def parse(path):
    ids, ev, t, scope = {}, {n: [] for n in SIG}, 0, []
    for line in open(path):
        l = line.split()
        if not l: continue
        if l[0] == "$scope": scope.append(l[2])
        elif l[0] == "$upscope": scope.pop()
        elif l[0] == "$var" and scope == ["tb"] and l[4] in SIG: ids[l[3]] = l[4]
        elif l[0].startswith("#"): t = int(l[0][1:])
        elif l[0][0] in "01xz" and len(l[0]) > 1 and l[0][1:] in ids: ev[ids[l[0][1:]]].append((t, int(l[0][0]) if l[0][0] in "01" else 0))
    return ev
def val(ev, t):
    v = ev[0][1] if ev else 0
    for tt, vv in ev:
        if tt <= t: v = vv
        else: break
    return v
for md in range(4):
    f = f"{root}/sim/spi_mode{md}.vcd"
    if not os.path.exists(f): continue
    ev = parse(f); cpol, cpha = md >> 1, md & 1
    cs = ev["cs_n"]; fall = next(t for t, v in cs if v == 0 and t > 0); rise = next(t for t, v in cs if v == 1 and t > fall)
    # window: 100 ns before cs_n falls (but never earlier than just after the last pre-frame sclk
    # transition, i.e. the idle-level settling after the mode inputs change), to 100 ns after it rises
    pre = [t for t, v in ev["sclk"] if t < fall]
    t0 = max(fall - 100_000, (pre[-1] + 10_000) if pre else 0); t1 = rise + 100_000   # ps
    fig, ax = plt.subplots(len(SIG), 1, figsize=(13, 5.2), sharex=True)
    for a, n in zip(ax, SIG):
        pts = [(t0, val(ev[n], t0))] + [(t, v) for t, v in ev[n] if t0 < t < t1]
        xs, ys = [], []
        for i, (t, v) in enumerate(pts):
            if i: xs.append(t / 1000); ys.append(pts[i-1][1])
            xs.append(t / 1000); ys.append(v)
        xs.append(t1 / 1000); ys.append(ys[-1])
        a.step(xs, ys, where="post", lw=1.6, color="#1f4e79"); a.set_ylim(-0.3, 1.4); a.set_yticks([]); a.set_ylabel(n, rotation=0, ha="right", va="center")
        for s in ("top", "right"): a.spines[s].set_visible(False)
    sc = [t for t, v in ev["sclk"] if fall <= t <= rise]      # only edges inside the frame (cs_n low)
    for i, t in enumerate(sc):
        lead = (i % 2 == 0); samp = (lead == (cpha == 0))
        for a in (ax[1], ax[2], ax[3]): a.axvline(t / 1000, color=("#c0392b" if samp else "#27ae60"), ls=":", lw=0.9)
        ax[1].text(t / 1000, 1.15, "S" if samp else "L", color=("#c0392b" if samp else "#27ae60"), ha="center", fontsize=7)
    ax[0].set_title(f"SPI mode {md}  (CPOL={cpol}, CPHA={cpha}): idle {'high' if cpol else 'low'}, sample on {'rising' if not (cpol ^ cpha) else 'falling'} edge (S, red), shift on the other (L, green); master 0xA5, slave 0x33, MSB first")
    ax[-1].set_xlabel("time (ns)")
    os.makedirs(f"{root}/docs", exist_ok=True); plt.tight_layout(); plt.savefig(f"{root}/docs/spi_mode{md}.png", dpi=130); plt.close()
    print("wrote", f"docs/spi_mode{md}.png")
