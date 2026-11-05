#!/usr/bin/env python3
"""
Usage:
    python3 experiment/plot_workload_sweep.py

Description:
    Workload sweep (UPDATE_RATIO と RECORDS を変えた sweep) の結果を可視化する。
    xl170 (Broadwell) で 9 条件 (A: UPDATE_RATIO x 5, B: RECORDS x 4) を実施。

Parameters:
    ハードコード (raw.csv パス):
      base: experiment/results/broadwell/workload_sweep_xl170/

Output:
    experiment/results/plots/v5/workload_update_ratio.pdf    - UPDATE_RATIO 5 条件比較
    experiment/results/plots/v5/workload_records.pdf         - RECORDS 5 条件比較 (r=1 共通)
    paper/figures/preview_workload_update_ratio-1.png
    paper/figures/preview_workload_records-1.png
"""
import csv
import os
import subprocess
from statistics import mean

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

plt.rcParams["font.family"] = "Noto Sans CJK JP"
plt.rcParams["axes.unicode_minus"] = False

BASE = "experiment/results/broadwell/workload_sweep_xl170"
OUTDIR = "experiment/results/plots/v5"
PAPER_FIGDIR = "paper/figures"


def load(path):
    """returns dict {N: (mean_qps, master_qps)}"""
    per_label = {}
    with open(path) as f:
        for r in csv.DictReader(f):
            try:
                q = float(r["QPS"])
            except (KeyError, ValueError):
                continue
            per_label.setdefault(r["label"], []).append(q)
    out = {}
    master = None
    for lab, vs in per_label.items():
        m = mean(vs)
        if lab == "master":
            master = m
        else:
            try:
                n = int(lab.lstrip("N"))
                out[n] = m
            except ValueError:
                pass
    return out, master


def _save_and_preview(fig, outname, title_note):
    import shutil
    pdf = os.path.join(OUTDIR, f"{outname}.pdf")
    fig.savefig(pdf, bbox_inches="tight")
    plt.close(fig)
    print(f"[write] {pdf}  ({title_note})")

    paper_pdf = os.path.join(PAPER_FIGDIR, f"{outname}.pdf")
    shutil.copyfile(pdf, paper_pdf)
    subprocess.run(["pdftoppm", "-r", "200", "-png", pdf,
                    os.path.join(PAPER_FIGDIR, f"preview_{outname}")],
                   check=True)
    print(f"[png  ] {PAPER_FIGDIR}/preview_{outname}-1.png")


def plot_curves(configs, outname, title_note):
    """絶対値版 (kQPS)"""
    fig, ax = plt.subplots(figsize=(5, 2.5))
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)

    for label, path, color in configs:
        data, master = load(path)
        ns = sorted(data.keys())
        qps = [data[n] / 1e3 for n in ns]
        ax.plot(ns, qps, marker="o", ms=4, lw=1.2, color=color, label=label)
        if master is not None:
            ax.axhline(master / 1e3, color=color, ls=":", lw=0.8, alpha=0.6)

    ax.set_xlabel("PAUSE 挿入回数 N", fontsize=12)
    ax.set_ylabel("スループット [kQPS]", fontsize=12)
    ax.set_xlim(0, 200)
    ax.margins(x=0.01)
    ax.tick_params(axis="both", labelsize=9)
    ax.grid(axis="y", linestyle=":", alpha=0.2)
    ax.legend(loc="lower center", bbox_to_anchor=(0.5, 1.02),
              fontsize=10, ncol=5, frameon=False,
              handlelength=1.2, columnspacing=0.9, labelspacing=0.3)
    fig.subplots_adjust(left=0.14, right=0.98, top=0.84, bottom=0.22)
    _save_and_preview(fig, outname, title_note)


def plot_curves_normalized(configs, outname, title_note):
    """各条件の master で正規化した版 (スピンによる改善率)"""
    fig, ax = plt.subplots(figsize=(5, 2.5))
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)

    ax.axhline(1.0, color="black", ls="--", lw=0.6, alpha=0.5)

    for label, path, color in configs:
        data, master = load(path)
        if master is None:
            continue
        ns = sorted(data.keys())
        ratio = [data[n] / master for n in ns]
        ax.plot(ns, ratio, marker="o", ms=4, lw=1.2, color=color, label=label)

    ax.set_xlabel("PAUSE 挿入回数 N", fontsize=12)
    ax.set_ylabel("スループット改善率\n(各条件の master 比)", fontsize=12)
    ax.set_xlim(0, 200)
    ax.margins(x=0.01)
    ax.tick_params(axis="both", labelsize=9)
    ax.grid(axis="y", linestyle=":", alpha=0.2)
    ax.legend(loc="lower center", bbox_to_anchor=(0.5, 1.02),
              fontsize=10, ncol=5, frameon=False,
              handlelength=1.2, columnspacing=0.9, labelspacing=0.3)
    fig.subplots_adjust(left=0.14, right=0.98, top=0.84, bottom=0.22)
    _save_and_preview(fig, outname, title_note)


def dump_table(configs, name):
    print(f"\n=== {name} ===")
    print(f"{'condition':20s} | {'master kQPS':>12s} | {'peak N':>7s} | {'peak kQPS':>10s} | {'ratio (peak/master)':>20s}")
    print("-" * 85)
    for label, path, _ in configs:
        data, master = load(path)
        ns = sorted(data.keys())
        qps = [data[n] for n in ns]
        peak_i = max(range(len(qps)), key=lambda i: qps[i])
        print(f"{label:20s} | {master/1e3:>12.0f} | {ns[peak_i]:>7d} | {qps[peak_i]/1e3:>10.0f} | {qps[peak_i]/master:>18.3f}×")


def main():
    os.makedirs(OUTDIR, exist_ok=True)
    os.makedirs(PAPER_FIGDIR, exist_ok=True)

    # A: UPDATE_RATIO sweep (RECORDS=1 固定)
    A_configs = [
        ("GET-only (u=0.0)",  f"{BASE}/u0.0_r1/raw.csv",  "#377EB8"),
        ("GET:SET=3:1 (u=0.25)", f"{BASE}/u0.25_r1/raw.csv", "#984EA3"),
        ("GET:SET=1:1 (u=0.5)",  f"{BASE}/u0.5_r1/raw.csv",  "#4DAF4A"),
        ("GET:SET=1:3 (u=0.75)", f"{BASE}/u0.75_r1/raw.csv", "#FF7F00"),
        ("SET-only (u=1.0)",  f"{BASE}/u1.0_r1/raw.csv",  "#E41A1C"),
    ]
    plot_curves(A_configs, "workload_update_ratio", "UPDATE_RATIO sweep (abs)")
    plot_curves_normalized(A_configs, "workload_update_ratio_norm", "UPDATE_RATIO sweep (normalized)")
    dump_table(A_configs, "A: UPDATE_RATIO sweep (RECORDS=1)")

    # B: RECORDS sweep (UPDATE_RATIO=0.5 固定)
    B_configs = [
        ("records=1",     f"{BASE}/u0.5_r1/raw.csv",     "#4DAF4A"),
        ("records=10",    f"{BASE}/u0.5_r10/raw.csv",    "#377EB8"),
        ("records=100",   f"{BASE}/u0.5_r100/raw.csv",   "#984EA3"),
        ("records=1000",  f"{BASE}/u0.5_r1000/raw.csv",  "#FF7F00"),
        ("records=10000", f"{BASE}/u0.5_r10000/raw.csv", "#E41A1C"),
    ]
    plot_curves(B_configs, "workload_records", "RECORDS sweep (abs)")
    plot_curves_normalized(B_configs, "workload_records_norm", "RECORDS sweep (normalized)")
    dump_table(B_configs, "B: RECORDS sweep (UPDATE_RATIO=0.5)")


if __name__ == "__main__":
    main()
