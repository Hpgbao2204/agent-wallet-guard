"""RQ3 figure: nine panels on the cost for legitimate users."""
import json
import pathlib

import numpy as np
import pandas as pd
from matplotlib.lines import Line2D

from style import *  # noqa: F403
from style import plt

R = pathlib.Path(__file__).resolve().parents[1] / "results"
D = R / "rq3"
LIMITS = [("gross", "Gross outflow", AQUA, "-"), ("per_op", "Per operation (unsafe)", ORANGE, "--"),
          ("spot", "Spot net value (unsafe)", VIOLET, "--"), ("ours", "Ours", BLUE, "-")]
PAIRS = ["USDC/ETH", "USDT/ETH", "USDC/BTC", "USDT/BTC", "ETH/BTC", "ETH/LINK", "USDC/USDT"]


def main():
    acc = pd.read_csv(D / "accounts.csv.gz")
    ops = pd.read_csv(D / "operations.csv.gz")
    ref = pd.read_csv(D / "refusals.csv")
    gas = pd.read_csv(D / "gas.csv")
    info = json.loads((D / "info.json").read_text())
    fig, axs = plt.subplots(3, 3, figsize=(PAGE, 5.15))
    fig.subplots_adjust(left=0.065, right=0.985, top=0.925, bottom=0.065, wspace=0.3, hspace=0.52)
    ax = axs.ravel()

    a = ax[0]
    for k, _, col, ls in LIMITS:
        r = ref[ref.limit == k]
        a.plot(r.budget, r.refused * 100, color=col, ls=ls)
    g, o = (ref[ref.limit == k].refused.to_numpy() * 100 for k in ("gross", "ours"))
    a.fill_between(r.budget, o, g, color=BLUE, alpha=0.1, lw=0)
    a.set(xscale="log", xlim=(10, 1e6), ylim=(0, 100), xlabel="budget $B$ per day (dollars)", ylabel="swaps refused (%)")
    title(a, 0, "Refused operations")

    b = ax[1]
    for k, _, col, ls in LIMITS:
        v = np.sort(np.maximum(acc[k], 1e-2))
        b.plot(v, 100 * (1 - np.arange(len(v)) / len(v)), color=col, ls=ls)
    b.set(xscale="log", xlim=(1e-1, 1e7), ylim=(0, 100), xlabel="budget without any refusal (dollars)", ylabel="accounts above (%)")
    title(b, 1, "Budget that an account needs")

    c = ax[2]
    s = acc.sample(min(4000, len(acc)), random_state=1)
    c.scatter(s.gross, s.ours, s=1.6 + 2.2 * np.log10(s.operations), color=BLUE, alpha=0.28, lw=0)
    x = np.array([1, 1e8])
    for f in (1, 10, 100):
        c.plot(x, x / f, color=INK, lw=0.7, ls="--" if f > 1 else "-")
        c.annotate(f"{f}×" if f > 1 else "equal", (5e6, 5e6 / f), xytext=(0, 3), textcoords="offset points", fontsize=6, ha="right",
                   rotation=0, bbox=dict(fc="white", ec="none", pad=0.4))
    c.set(xscale="log", yscale="log", xlim=(1, 1e7), ylim=(1e-2, 1e7), xlabel="need under gross outflow (dollars)", ylabel="need under ours (dollars)")
    title(c, 2, "Each account")

    # advantage per pair, 10 to 90 percent, quartiles, and median
    ops = ops[ops.ours > 0]
    have = [q for q in PAIRS if (ops.pair == q).sum() >= 50]
    d = ax[3]
    for y, q in enumerate(have):
        v = (ops.gross / ops.ours)[ops.pair == q]
        q10, q25, q50, q75, q90 = np.quantile(v, [0.1, 0.25, 0.5, 0.75, 0.9])
        d.plot([q10, q90], [y, y], color=BLUE, lw=1)
        d.plot([q25, q75], [y, y], color=BLUE, lw=4.5, alpha=0.45, solid_capstyle="butt")
        d.plot(q50, y, "o", color=BLUE, ms=4, mec="white", mew=0.5)
        d.annotate(f"{q50:.0f}×", (q90, y), xytext=(4, 0), textcoords="offset points", fontsize=5.8, va="center")
    d.set_xscale("log")
    d.set_xlim(None, 230)
    d.set_yticks(range(len(have)), have)
    d.set_ylim(len(have) - 0.5, -0.8)
    d.grid(axis="y", visible=False)
    d.set_xlabel("charge of gross outflow / charge of ours")
    pd_ = d.get_position()
    d.set_position([pd_.x0 + 0.022, pd_.y0, pd_.width - 0.022, pd_.height])
    title(d, 3, "Advantage by pair")

    # what the charge consists of
    e = ax[4]
    spread = [100 * np.median((ops.ours / ops.notional - ops.slippage)[ops.pair == q]) for q in have]
    slip = [100 * np.median(np.maximum(ops.slippage[ops.pair == q], 0)) for q in have]
    e.bar(range(len(have)), spread, color=BLUE, width=0.62, label="oracle band")
    e.bar(range(len(have)), slip, bottom=spread, color=YELLOW, width=0.62, label="execution against the report", edgecolor="white", lw=0.5)
    e.set_xticks(range(len(have)), [q.replace("/", "/\n") for q in have], fontsize=5.6)
    e.grid(axis="x", visible=False)
    e.set(ylabel="median charge (% of notional)", ylim=(0, max(spread) * 1.3))
    e.legend(loc="upper left", ncol=1, fontsize=5.8, handlelength=0.9)
    title(e, 4, "Parts of the charge")

    f = ax[5]
    m = pd.read_csv(D / "band.csv")
    f.fill_between(m.band * 100, m.q10, m.q90, color=BLUE, alpha=0.12, lw=0)
    f.fill_between(m.band * 100, m.q25, m.q75, color=BLUE, alpha=0.22, lw=0)
    f.plot(m.band * 100, m.q50, "-o", color=BLUE, ms=3, mec="white", mew=0.4)
    z = np.geomspace(m.band.min(), m.band.max(), 60)
    st = 0.005 * z / info["eps"]["ETH"]  # the stable band scales with the others
    sl = info["median_slippage"]
    # a swap that sells the stable asset: x e^{eps_s} - x (1 - s) e^{-eps_v}
    f.plot(z * 100, np.exp(st) / (np.exp(st) - (1 - sl) * np.exp(-z)), color=INK, lw=0.8, ls="--")
    f.axvline(info["eps"]["ETH"] * 100, color=RED, lw=0.8)
    f.annotate("calibrated", (info["eps"]["ETH"] * 100, 700), xytext=(-3, 0), textcoords="offset points", fontsize=6, ha="right")
    f.set(xscale="log", yscale="log", ylim=(3, 1500), xlabel="band of volatile assets (%)", ylabel="need, gross / ours")
    f.set_xticks([0.5, 1, 2, 5, 10], ["0.5", "1", "2", "5", "10"])
    f.legend(handles=[Line2D([], [], color=BLUE, marker="o", ms=3, label="accounts"), Line2D([], [], color=INK, lw=0.8, ls="--", label="Theorem 4")],
             loc="lower left", fontsize=5.8)
    title(f, 5, "Advantage against the band")

    # price of precision of the ring
    g_ = ax[6]
    sl_ = pd.read_csv(D / "slots.csv")
    gs = gas[gas.sweep == "slots"].set_index("slots").gas
    xs = np.interp(sl_.slots, gs.index, gs) / 1e3
    for col, key, lab in ((BLUE, "mean", "mean"), (MAGENTA, "q90", "90% of accounts"), (RED, "q99", "99% of accounts")):
        g_.plot(xs, 100 * (sl_[key] - 1), "-o", color=col, ms=3, mec="white", mew=0.4, label=lab)
    for x_, y_, n in zip(xs, 100 * (sl_.q99 - 1), sl_.slots):
        g_.annotate(f"$m$={n}" if n in (1, 6, 24, 96) else "", (x_, y_), xytext=(3, 4), textcoords="offset points", fontsize=5.8)
    g_.set(xlabel="gas of the hook (thousands)", ylabel="extra budget (%)", ylim=(0, 95), xlim=(90, 375))
    g_.legend(loc="upper right", fontsize=5.8)
    title(g_, 6, "Slots: precision against gas")

    h = ax[7]
    for key, col, mk, lab in (("assets", BLUE, "o", "assets"), ("spenders", ORANGE, "s", "spenders"), ("entries", AQUA, "D", "certificate entries")):
        t = gas[gas.sweep == key]
        h.plot(t[key], t.gas / 1e3, color=col, marker=mk, ms=3, mec="white", mew=0.4, label=lab)
    h.set(xlabel="number of", ylabel="gas of the hook (thousands)", ylim=(0, None))
    h.legend(loc="lower right", fontsize=5.8)
    title(h, 7, "Gas")

    w = ax[8]
    t = pd.read_csv(D / "wealth.csv")
    for key, col, lab in (("hold", BLUE, "hold ETH"), ("random", AQUA, "random"), ("momentum", ORANGE, "momentum"), ("reversal", MAGENTA, "reversal")):
        q = t[(t.strategy == key) & (t["tail"] > 0)]
        w.step(q.x * 100, q["tail"], color=col, label=lab, where="post", lw=1)
    q = t[t.strategy == "bound"]
    w.plot(q.x * 100, q["tail"], color=INK, ls="--", lw=0.9, label="Theorem 8")
    w.set(yscale="log", ylim=(1e-3, 40), xlim=(0, 20), xlabel="market loss in one day (% of holdings)", ylabel="share of days above")
    w.legend(loc="upper right", ncol=2, fontsize=5.6)
    title(w, 8, "Loss from the market")

    fig.legend(handles=[Line2D([], [], color=col, ls=ls, label=lab) for _, lab, col, ls in LIMITS], loc="upper center", ncol=4,
               bbox_to_anchor=(0.52, 1.0), handlelength=2.2, columnspacing=1.8)
    save(fig, R / "figures" / "rq3")


if __name__ == "__main__":
    main()
