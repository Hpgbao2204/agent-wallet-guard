"""RQ2 figure: nine panels on loss under attack."""
import pathlib

import numpy as np
import pandas as pd
from matplotlib.lines import Line2D
from matplotlib.patches import Rectangle

from style import *  # noqa: F403
from style import plt

R = pathlib.Path(__file__).resolve().parents[1] / "results"
D = R / "rq2"
LIMITS = [("none", "No limit", RED, "X"), ("per_op", "Per operation", ORANGE, "s"), ("spot", "Spot net value", VIOLET, "D"),
          ("fixed_period", "Fixed period", YELLOW, "^"), ("gross", "Gross outflow", AQUA, "v"), ("ours", "Ours", BLUE, "o")]
ATTACKS = [("transfer", "Direct transfer"), ("hostile_pool", "Hostile pool"), ("spread_drain", "Oracle-spread drain"),
           ("split", "Splitting"), ("period_border", "Period border"), ("certificate", "Hostile certificate"),
           ("signature", "Payment signature"), ("allowance", "Residual allowance"), ("untracked_sale", "Untracked sale")]


def loglike(ax, axis="y", lo=1e-1, hi=3e4):
    getattr(ax, f"set_{axis}scale")("log")
    getattr(ax, f"set_{axis}lim")(lo, hi)


def main():
    lib = pd.concat([pd.read_csv(f) for f in D.glob("library_*.csv")]).set_index(["limit", "attack"]).ratio
    runs = pd.concat([pd.read_csv(f) for f in D.glob("search_*.csv")])
    runs[["ratio", "best"]] /= 1e6
    fig, axs = plt.subplots(3, 3, figsize=(PAGE, 4.85))
    fig.subplots_adjust(left=0.115, right=0.985, top=0.91, bottom=0.07, wspace=0.36, hspace=0.55)
    ax = axs.ravel()

    # (a) attack library
    a = ax[0]
    shown = [x for x in ATTACKS if x[0] not in ("allowance", "untracked_sale")]
    for y, (key, _) in enumerate(shown):
        a.axhline(y, color=GRID, lw=0.6, zorder=0)
        for j, (lim, _, col, mk) in enumerate(LIMITS):
            v = lib[(lim, key)]
            a.plot(max(v, 0.013), y + (j - 2.5) * 0.12, mk, ms=3.8, color=col, mec="white", mew=0.4)
    a.axvline(1, color=INK, lw=0.8, ls="--")
    loglike(a, "x", 1e-2, 3e4)
    a.set_yticks(range(len(shown)), [n for _, n in shown])
    a.invert_yaxis()
    a.grid(axis="y", visible=False)
    a.set_xlabel("largest window loss / $B$")
    title(a, 0, "Attack library")

    # (b) share of the budget that the best attack leaves unused under our limit
    b = ax[1]
    left = [(name, 1 - lib[("ours", k)]) for k, name in ATTACKS] + [("Search (best of 20,000)", 1 - runs[runs.limit == "ours"].best.max())]
    left.sort(key=lambda t: -t[1])
    floor = 1e-6
    for y, (name, v) in enumerate(left):
        v = max(v, floor)
        b.plot([floor / 3, v], [y, y], color=BLUE, lw=2.2, alpha=0.3, solid_capstyle="butt")
        b.plot(v, y, "o", color=BLUE, ms=4.2, mec="white", mew=0.5)
        text = "no loss" if v >= 1 else (r"$\leq 10^{-6}$" if v <= floor else "")
        if text:
            b.annotate(text, (v, y), xytext=(-5, 0) if v >= 1 else (5, 0), textcoords="offset points", fontsize=5.6,
                       ha="right" if v >= 1 else "left", va="center", color=INK,
                       bbox=dict(fc="white", ec="none", pad=0.6))
    b.set_xscale("log")
    b.set_xlim(floor / 3, 2)
    b.set_xticks([1e-6, 1e-4, 1e-2, 1])
    b.set_yticks(range(len(left)), [n for n, _ in left], fontsize=5.8)
    b.set_ylim(len(left) - 0.5, -0.6)
    b.grid(axis="y", visible=False)
    b.set_xlabel(r"budget left after the best attack / $B$")
    pb = b.get_position()
    b.set_position([pb.x0 + 0.055, pb.y0, pb.width - 0.055, pb.height])
    title(b, 1, "Our limit, unused budget")

    # (c) progress of the search
    c = ax[2]
    for lim, name, col, _ in LIMITS:
        p = runs[runs.limit == lim].pivot(index="eval", columns="seed", values="best").dropna(axis=1)
        x = p.index + 1
        c.fill_between(x, np.maximum(p.min(axis=1), 1e-2), p.max(axis=1), color=col, alpha=0.15, lw=0)
        c.plot(x, np.maximum(p.median(axis=1), 1e-2), color=col)
    c.axhline(1, color=INK, lw=0.8, ls="--")
    c.set_xscale("log")
    loglike(c, "y", 1e-1, 3e4)
    c.set_xlim(1, x.max())
    c.set_xlabel("attack sequences tried")
    c.set_ylabel("best loss / $B$")
    title(c, 2, "Progress of the search")

    # (d) distribution over all sequences
    d = ax[3]
    for lim, name, col, _ in LIMITS:
        v = np.sort(runs[runs.limit == lim].ratio.to_numpy())
        d.plot(np.maximum(v, 1e-3), 1 - np.arange(len(v)) / len(v), color=col, drawstyle="steps-post",
               ls=(0, (3, 2)) if lim == "gross" else "-", zorder=4 if lim == "gross" else 3)
    d.axvline(1, color=INK, lw=0.8, ls="--")
    d.set_xscale("log")
    d.set_yscale("log")
    d.set_xlim(1e-2, 3e4)
    d.set_xlabel("window loss / $B$")
    d.set_ylabel("share of sequences above")
    title(d, 3, "All attack sequences")

    # (e) ablation: slope from the full protocol to the protocol without one rule
    e = ax[4]
    gas = pd.read_csv(D / "gas_burn.csv")
    g = gas.groupby("rule").paid_over_allowance.max() / 1e6
    abl = [("Allowance rule", lib[("ours", "allowance")], lib[("ours_no_allowance_rule", "allowance")], BLUE),
           ("Registration", lib[("ours", "signature")], lib[("ours_no_registration", "signature")], ORANGE),
           ("Closed policy", lib[("ours", "untracked_sale")], lib[("ours_open_policy", "untracked_sale")], AQUA),
           ("Sliding window", lib[("ours", "period_border")], lib[("fixed_period", "period_border")], VIOLET),
           ("Gas rule", g["with"], g["without"], YELLOW)]
    for name, v0, v1, col in abl:
        e.plot([0, 1], [max(v0, 0.1), v1], "-o", color=col, ms=3.6, mec="white", mew=0.4, clip_on=False)
    for name, v1, yy in [(n, v, v * {"Registration": 1.25, "Closed policy": 0.72}.get(n, 1)) for n, _, v, _ in abl]:
        e.text(1.06, yy, f"{name} ({v1:,.0f}×)" if v1 >= 10 else f"{name} ({v1:.1f}×)", va="center", fontsize=6.2, color=INK)
    e.axhline(1, color=INK, lw=0.8, ls="--")
    loglike(e, "y", 0.1, 3e4)
    e.set_xlim(-0.12, 2.25)
    e.set_xticks([0, 1], ["all rules", "one removed"])
    e.set_ylabel("loss / limit")
    title(e, 4, "Effect of each rule")

    # (f), (g) beyond the band
    f, h = ax[5], ax[6]
    bb = pd.read_csv(D / "beyond_band.csv")
    for (cap, q), col in zip(bb.groupby("cap_over_budget"), (AQUA, BLUE, VIOLET, MAGENTA)):
        q = q[q.zeta_bp > 0]
        f.plot(q.zeta_bp, q.bound_ratio / 1e6, color=col, lw=1)
        f.plot(q.zeta_bp, q.loss_ratio / 1e6, "o", color=col, ms=3.4, mec="white", mew=0.4)
        f.text(q.zeta_bp.iloc[-1] * 1.15, q.bound_ratio.iloc[-1] / 1e6, f"$H={cap}B$", va="center", fontsize=6.2)
        h.plot(q.zeta_bp, q.loss_ratio / q.bound_ratio, "-o", color=col, ms=3, mec="white", mew=0.4, label=f"$H={cap}B$")
    f.set_xscale("log")
    f.set_yscale("log")
    f.set_xlim(4, 5000)
    f.set_xticks([10, 100, 1000])
    f.set_xlabel(r"excess error $\zeta$ (basis points)")
    f.set_ylabel("loss / $B$")
    f.legend(handles=[Line2D([], [], color=MUTED, lw=1, label="Theorem 7"),
                      Line2D([], [], color=MUTED, marker="o", ls="", ms=3.4, label="attack")], loc="upper left")
    title(f, 5, "Oracle outside its band")
    h.axhline(1, color=INK, lw=0.8, ls="--")
    h.set_xscale("log")
    h.set_ylim(0.9, 1.005)
    h.set_xlabel(r"excess error $\zeta$ (basis points)")
    h.set_ylabel("attack / bound")
    h.legend(loc="lower left")
    title(h, 6, "Tightness of Theorem 7")

    # (h) deployed limits
    k = ax[7]
    dr = pd.read_csv(D / "legacy_drain.csv")
    for (bp, q), col in zip(dr.groupby("error_bp"), (AQUA, ORANGE, RED)):
        y = q.value_left / 1e12
        k.fill_between(q["round"], y, 1, color=col, alpha=0.10, lw=0)
        k.plot(q["round"], y, color=col)
        k.text(202, y.iloc[-1], f"{bp / 100:g}%", va="center", fontsize=6.2)
    k.plot(dr["round"].unique(), 1 - dr[dr.error_bp == 100].dhedge_recorded / 1e6, color=INK, ls=":", lw=1.2)
    k.text(100, 1.02, "loss recorded by both limits: 0", ha="center", fontsize=6.2, color=INK)
    k.set_ylim(0, 1.12)
    k.set_xlim(0, 232)
    k.set_xlabel("changes of sign of the oracle error")
    k.set_ylabel("value left in the fund")
    title(k, 7, "Enzyme and dHEDGE code")

    # (i) gas
    m = ax[8]
    for rule, col in (("without", RED), ("with", BLUE)):
        q = gas[gas.rule == rule]
        m.step(q.operation, q.paid_over_allowance / 1e6, color=col, where="post")
        m.text(39, q.paid_over_allowance.iloc[-1] / 1e6 * (0.42 if rule == "without" else 0.35), f"{rule} the gas rule", ha="right", fontsize=6.2)
    m.axhline(1, color=INK, lw=0.8, ls="--")
    loglike(m, "y", 1e-2, 1e3)
    m.set_xlabel("operations sent by the attacker")
    m.set_ylabel("fees paid / $G$")
    title(m, 8, "Fees with a hostile bundler")

    handles = [Line2D([], [], color=col, marker=mk, ms=4, mec="white", mew=0.4, label=name) for _, name, col, mk in LIMITS]
    handles.append(Line2D([], [], color=INK, ls="--", lw=0.8, label="signed limit"))
    fig.legend(handles=handles, loc="upper center", ncol=7, bbox_to_anchor=(0.53, 1.0), columnspacing=1.4)
    (R / "figures").mkdir(exist_ok=True)
    save(fig, R / "figures" / "rq2")


if __name__ == "__main__":
    main()
