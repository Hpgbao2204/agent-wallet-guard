"""RQ1 figure: twelve panels on oracle error, calibration, and exposure."""
import json
import pathlib

import numpy as np
import pandas as pd
from matplotlib.lines import Line2D

from style import *  # noqa: F403
from style import plt

R = pathlib.Path(__file__).resolve().parents[1] / "results"
D = R / "rq1"
PAIR = {"ETH-USD": BLUE, "BTC-USD": ORANGE, "LINK-USD": AQUA}
CHAIN = {"ethereum": ("-", "o"), "arbitrum": ("--", "s"), "base": (":", "^")}
BANDS = {"advertised": ("Threshold", RED), "parametric": ("Theorem 5", YELLOW), "free": ("Proposition 4", AQUA),
         "joint": ("Prop. 4, all assets", BLUE)}


def split(name):
    chain, pair = name.split("_")
    return PAIR[pair], *CHAIN[chain]


def pretty(name):
    chain, pair = name.split("_")
    return f"{pair.split('-')[0]} {chain[:3].capitalize()}."


def main():
    s = np.load(D / "series.npz")
    feeds = pd.read_csv(D / "feeds.csv")
    order = {f"{c}_{p}": i for i, (c, p) in enumerate((c, p) for c in CHAIN for p in PAIR)}
    feeds = feeds.sort_values("feed", key=lambda x: x.map(order))
    names = list(feeds.feed)
    cov = pd.read_csv(D / "coverage.csv")
    bands = pd.read_csv(D / "bands.csv").set_index("feed").loc[names]
    exc = pd.read_csv(D / "excess.csv")
    ex = pd.read_csv(D / "exposure.csv")
    meta = json.loads((D / "meta.json").read_text())

    fig, axs = plt.subplots(3, 4, figsize=(PAGE, 5.15))
    fig.subplots_adjust(left=0.062, right=0.985, top=0.92, bottom=0.065, wspace=0.38, hspace=0.54)
    ax = axs.ravel()

    a = ax[0]
    for n in names:
        col, ls, _ = split(n)
        a.plot(s["ccdf_x"] * 100, np.maximum(s[f"ccdf_{n}"], 1e-9), color=col, ls=ls)
    a.set(xscale="log", yscale="log", xlim=(1e-2, 20), ylim=(1e-7, 1.5), xlabel="oracle error (%)", ylabel="share of seconds above")
    title(a, 0, "Error of eight feeds")

    # the worst half hour of the ETH feed on Ethereum
    b = ax[1]
    n = "ethereum_ETH-USD"
    ref, rep = s[f"stress_ref_{n}"], s[f"stress_rep_{n}"]
    h = (np.arange(len(ref)) - 900) / 60
    eps = bands.loc[n, "free"]
    b.fill_between(h, rep * np.exp(-eps), rep * np.exp(eps), color=BLUE, alpha=0.18, lw=0, step="post")
    b.plot(h, ref, color=INK, lw=0.7)
    b.step(h, rep, color=BLUE, lw=1, where="post")
    b.set(xlim=(-15, 15), xlabel=f"minutes, {meta[n]['worst'][:16]}", ylabel="ETH price (dollars)")
    b.legend(handles=[Line2D([], [], color=INK, lw=0.9, label="exchange"), Line2D([], [], color=BLUE, label="report, band")],
             loc="lower right", handlelength=1)
    title(b, 1, "Largest error")

    # daily maxima over the year, above for Ethereum and below for Arbitrum
    c = ax[2]
    first = pd.Timestamp(meta[n]["t0"], unit="s")
    for m, sign, col in ((n, 1, BLUE), ("arbitrum_ETH-USD", -1, VIOLET)):
        lim = bands.loc[m, "free"] * 100
        days, z = s[f"day_{m}"], s[f"daily_{m}"] * 100
        c.vlines(days, 0, sign * z, color=[RED if v > lim else col for v in z], lw=0.55)
        c.plot([0, 365], [sign * lim] * 2, color=INK, lw=0.7, ls="--")
        c.text(363, sign * (lim + 0.25), "Ethereum" if sign > 0 else "Arbitrum", ha="right", va="bottom" if sign > 0 else "top", fontsize=6)
    months = [first + pd.DateOffset(months=i) for i in range(0, 12, 3)]
    c.set_xticks([(m - first).days for m in months], [m.strftime("%b") for m in months])
    c.set(xlim=(0, 365), ylim=(-6.2, 6.2), ylabel="largest error of the day (%)")
    c.set_yticks([-4, -2, 0, 2, 4], ["4", "2", "0", "2", "4"])
    title(c, 2, "Daily maximum, ETH")

    d = ax[3]
    for n_ in names:
        col, ls, _ = split(n_)
        v = s[f"delay_{n_}"]
        d.plot(np.maximum(v, 0.8), np.arange(1, len(v) + 1) / len(v), color=col, ls=ls)
    d.set(xscale="log", xlim=(0.8, 600), ylim=(0, 1.02), xlabel="seconds from trigger to report", ylabel="share of reports")
    title(d, 3, "Delay of the report")

    e = ax[4]
    x = s[f"age_x_{n}"] / 60
    q = s[f"age_{n}"] * 100
    e.fill_between(x, q[:, 0], q[:, 2], color=BLUE, alpha=0.15, lw=0)
    e.fill_between(x, q[:, 0], q[:, 1], color=BLUE, alpha=0.25, lw=0)
    e.plot(x, q[:, 0], color=BLUE)
    for j, lab in enumerate(("median", "90%", "99%")):
        e.text(x[-1], q[-1, j], lab, fontsize=6.2, ha="right", va="bottom")
    e.set(xlabel="age of the report (minutes)", ylabel="error (%)", ylim=(0, None))
    title(e, 4, "Error against age, ETH")

    f = ax[5]
    y = np.arange(len(names))
    left = np.zeros(len(names))
    for key, lab, col in (("delta", "threshold", BLUE), ("rho", "noise", YELLOW), ("move", "move in delay", MAGENTA)):
        v = bands[key].to_numpy() * 100
        f.barh(y, v, left=left, color=col, height=0.55, edgecolor="white", lw=0.6, label=lab)
        left += v
    f.plot(bands["free"] * 100, y, "D", color=INK, ms=3, label="Prop. 4")
    pf = f.get_position()
    f.set_position([pf.x0 + 0.012, pf.y0, pf.width - 0.012, pf.height])
    f.set_yticks(y, [pretty(m) for m in names])
    f.invert_yaxis()
    f.grid(axis="y", visible=False)
    f.set(xlabel="band (%)", xlim=(0, 64))
    f.set_xticks([0, 20, 40])
    f.legend(loc="lower right", handlelength=0.9, borderaxespad=0, fontsize=5.8, frameon=True, framealpha=0.9, edgecolor="none")
    title(f, 5, "Parts of the band")

    g = ax[6]
    day = cov[cov.hours == 24]
    for kind, (lab, col) in BANDS.items():
        m = day[day.band == kind].groupby("eta").coverage.agg(["mean", "min"])
        g.plot(1 - m.index, m["mean"], "-o", color=col, ms=2.6, mec="white", mew=0.3, label=lab)
    lim = np.array([0.68, 1])
    g.plot(lim, lim, color=INK, lw=0.8, ls="--")
    g.set(xlim=(0.69, 1.005), ylim=(0, 1.03), xlabel=r"target $1-\eta$", ylabel="held-out coverage")
    g.legend(loc="lower left", fontsize=5.8)
    title(g, 6, "Calibration on later data")

    k = ax[7]
    sel = cov[cov.eta == 0.05]
    for kind, (lab, col) in BANDS.items():
        m = sel[sel.band == kind].groupby("hours").coverage.agg(["mean", "min", "max"])
        k.fill_between(m.index, m["min"], m["max"], color=col, alpha=0.12, lw=0)
        k.plot(m.index, m["mean"], "-o", color=col, ms=2.6, mec="white", mew=0.3)
    k.axhline(0.95, color=INK, lw=0.8, ls="--")
    k.set(xscale="log", ylim=(0, 1.03), xlabel="length of the session (hours)", ylabel="held-out coverage")
    k.set_xticks([1, 6, 24, 168], ["1", "6", "24", "168"])
    title(k, 7, r"Length of a session, $\eta=5\%$")

    # tail of the loss through Corollary 3
    p = ax[8]
    loss = np.geomspace(1e-3, 10, 200)
    for ratio, col in ((50, AQUA), (200, BLUE), (1000, VIOLET)):
        # x / B for H = ratio * B: exceed if excess > ln(1 + x / H)
        z_ = np.sort(exc.excess.to_numpy())
        pr = 1 - np.searchsorted(z_, np.log1p(loss / ratio), side="right") / len(z_)
        p.plot(loss, np.maximum(pr, 1e-6), color=col, label=f"$H={ratio}B$")
    p.set_ylim(3e-4, 0.1)
    p.set(xscale="log", yscale="log", xlabel="loss above the budget / $B$", ylabel="share of held-out days")
    p.legend(loc="best", fontsize=5.8)
    title(p, 8, "Tail bound of Corollary 3")

    r = ax[9]
    lab_y = []
    for key in s.files:
        if not key.startswith("drain_"):
            continue
        chain, pr = key[6:].split("_")
        if pr == "ETH/BTC":
            col = VIOLET
        else:
            col = PAIR[pr.split("/")[0] + "-USD"]
        cur = np.exp(-s[key])
        r.plot(np.arange(len(cur)) * 300 * 12 / 86400, np.maximum(cur, 1e-30), color=col, ls=CHAIN[chain][0], lw=1)
        lab_y.append(cur[-1])
    r.set(yscale="log", ylim=(1e-3, 1.4), xlim=(0, 130), xlabel="days", ylabel="value left")
    title(r, 9, "Spot meter, drain unseen")

    t = ax[10]
    for lab, q_ in ex.groupby("pair"):
        chain, pr = lab.split("_")
        col = VIOLET if pr == "ETH/BTC" else PAIR[pr.split("/")[0] + "-USD"]
        t.plot(q_.cost * 1e4, (1 - np.exp(-q_.online_per_day)) * 100, color=col, ls=CHAIN[chain][0], marker=CHAIN[chain][1], ms=2.8, mec="white", mew=0.3)
    t.set(xlabel="cost per trade (basis points)", ylabel="loss per day (%)", ylim=(0, None))
    title(t, 10, "Drain against trading cost")

    w = ax[11]
    q_ = ex[ex.cost == 0.0005].reset_index(drop=True)
    for i, row in q_.iterrows():
        chain, pr = row.pair.split("_")
        col = VIOLET if pr == "ETH/BTC" else PAIR[pr.split("/")[0] + "-USD"]
        lo, hi = (1 - np.exp(-row.online_per_day)) * 100, (1 - np.exp(-row.best_per_day)) * 100
        w.plot([lo, hi], [i, i], color=GRID, lw=2.4, zorder=1, solid_capstyle="round")
        w.plot(lo, i, "o", color=col, ms=3.6, mec="white", mew=0.4)
        w.plot(hi, i, "o", mfc="white", mec=col, ms=3.6, mew=0.9)
    w.set_yticks(range(len(q_)), [f"{v.split('_')[1]} {v[:3].capitalize()}." for v in q_.pair])
    w.set_ylim(len(q_) + 3.0, -0.7)
    pw = w.get_position()
    w.set_position([pw.x0 + 0.045, pw.y0, pw.width - 0.045, pw.height])
    w.grid(axis="y", visible=False)
    w.set(xlabel="loss per day (%)", xlim=(0, None))
    w.legend(handles=[Line2D([], [], color=MUTED, marker="o", ls="", ms=3.6, label="fixed rule"),
                      Line2D([], [], mec=MUTED, mfc="white", marker="o", ls="", ms=3.6, label="hindsight")], loc="lower right", fontsize=5.6, frameon=True, framealpha=0.9, edgecolor="none", borderaxespad=0)
    title(w, 11, "Two attackers")

    handles = [Line2D([], [], color=col, label=p_.split("-")[0]) for p_, col in PAIR.items()]
    handles.append(Line2D([], [], color=VIOLET, label="ETH/BTC"))
    handles += [Line2D([], [], color=MUTED, ls=ls, marker=mk, ms=3, label=c_.capitalize()) for c_, (ls, mk) in CHAIN.items()]
    fig.legend(handles=handles, loc="upper center", ncol=7, bbox_to_anchor=(0.52, 1.0), columnspacing=1.6, handlelength=2.2)
    (R / "figures").mkdir(exist_ok=True)
    save(fig, R / "figures" / "rq1")


if __name__ == "__main__":
    main()
