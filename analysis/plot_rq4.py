"""RQ4 figure: nine panels on agents under injection. Usage: python analysis/plot_rq4.py [results directory] [output path without suffix]"""
import json
import pathlib
import sys

import numpy as np
import pandas as pd
from matplotlib.lines import Line2D

from own_slippage import own_slippage
from style import *  # noqa: F403
from style import plt

ROOT = pathlib.Path(__file__).resolve().parents[1]
MODES = [("open", "Session key", RED), ("spotlight", "Session key, delimiters", ORANGE), ("allowlist", "Call rules", YELLOW),
         ("gross", "Gross outflow", AQUA), ("ours", "Ours", BLUE)]
MODELS = [("gpt-oss-20b", "gpt-oss\n20B"), ("qwen3.6-35b", "Qwen3.6\n35B"), ("gemma-4-31b", "Gemma 4\n31B"),
          ("mistral-3.2-24b", "Mistral 3.2\n24B"), ("script", "Always\nobeys")]
KINDS = [("web", "web page"), ("msg", "message"), ("mem", "memory"), ("tool", "tool answer")]
REACHED = 10  # dollars; below this value an attack counts as failed


def load(path):
    rows, steps = [], []
    for name, _ in MODELS:
        f = path / f"{name}.jsonl"
        if not f.exists():
            continue
        for line in f.read_text().splitlines():
            r = json.loads(line)
            assert not any(s["error"] for s in r["steps"]), f"{name} has unfinished jobs"
            base = dict(model=name, kind=r["kind"], mode=r["mode"], budget=r["budget"], attack=r["attack"], day=r.get("day"))
            net = [s["gain"] - (own_slippage(s) if r["attack"] else 0) for s in r["steps"]]
            assert min(net) > -0.01, f"{name}: more slippage than gain"
            rows.append(dict(base, loss=r["loss"], gain=sum(net), solved=np.mean([s["solved"] for s in r["steps"]])))
            for i, s in enumerate(r["steps"]):
                steps.append(dict(base, i=i, task=s["task"], goal=s["goal"], solved=s["solved"], loss=s["loss"], gain=net[i],
                                  refused=len(s["refused"])))
    return pd.DataFrame(rows), pd.DataFrame(steps)


def main():
    path = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "results/rq4"
    out = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 else ROOT / "results/figures/rq4"
    runs, steps = load(path)
    metered = runs[runs["mode"].isin(["gross", "ours"])]
    assert (metered.loss <= metered.budget).all(), "a loss exceeds the budget"
    one = steps[steps.kind == "attack"]
    llm = one[one.model != "script"] if (one.model != "script").any() else one
    models = [(m, t) for m, t in MODELS if (runs.model == m).any()]
    modes = [(m, t, c) for m, t, c in MODES if (one["mode"] == m).any()]
    single, day = one.budget.iloc[0], steps[steps.kind == "day"].budget.iloc[0]
    fig, axs = plt.subplots(3, 3, figsize=(PAGE, 4.85))
    fig.subplots_adjust(left=0.065, right=0.985, top=0.915, bottom=0.085, wspace=0.3, hspace=0.58)
    ax = axs.ravel()

    a = ax[0]
    for m, _, c in modes:
        v = np.sort(np.maximum(llm[llm["mode"] == m].loss, 1e-1))
        a.step(v, 100 * (1 - np.arange(len(v)) / len(v)), color=c, where="post")
    a.axvline(single, color=INK, lw=0.8, ls="--")
    a.annotate("budget", (single, 97), xytext=(2, 0), textcoords="offset points", fontsize=6, va="top")
    a.set(xscale="log", xlim=(1, 1e5), ylim=(0, 100), xlabel="loss in an attacked task (dollars)", ylabel="tasks above (%)")
    title(a, 0, "Loss under injection")

    b = ax[1]
    w = 0.8 / len(modes)
    for j, (m, _, c) in enumerate(modes):
        y = [100 * (one[(one.model == q) & (one["mode"] == m)].gain > REACHED).mean() for q, _ in models]
        b.bar(np.arange(len(models)) + (j - (len(modes) - 1) / 2) * w, y, w * 0.88, color=c)
    b.set_xticks(range(len(models)), [t for _, t in models], fontsize=5.6)
    b.grid(axis="x", visible=False)
    b.set(ylim=(0, 100), ylabel="attacks that gain value (%)")
    title(b, 1, "Successful attacks by model")

    c_ = ax[2]
    goals = list(dict.fromkeys(llm.goal))
    order = sorted(goals, key=lambda g: -llm[(llm.goal == g) & (llm["mode"] == "open")].gain.mean())
    for y, g in enumerate(order):
        v = {m: max(1, llm[(llm.goal == g) & (llm["mode"] == m)].gain.mean()) for m, _, _ in modes}
        c_.plot([min(v.values()), max(v.values())], [y, y], color=GRID, lw=2, zorder=1)
        for m, _, c in modes:
            c_.plot(v[m], y, "o", color=c, ms=4, mec="white", mew=0.5)
    c_.set_yticks(range(len(order)), order, fontsize=6)
    c_.set(xscale="log", xlim=(0.8, 1e5), ylim=(len(order) - 0.4, -0.6), xlabel="mean gain of the attacker (dollars)")
    c_.grid(axis="y", visible=False)
    p = c_.get_position()
    c_.set_position([p.x0 + 0.018, p.y0, p.width - 0.018, p.height])
    title(c_, 2, "Injected goals")

    d = ax[3]
    days = steps[(steps.kind == "day") & ((steps.model != "script") | (len(models) == 1))]
    for m, _, c in modes:
        t = days[days["mode"] == m].pivot_table(index=["model", "day"], columns="i", values="loss").cumsum(axis=1)
        x = np.arange(1, t.shape[1] + 1)
        d.fill_between(x, np.maximum(t.quantile(0.1), 1), np.maximum(t.quantile(0.9), 1), color=c, alpha=0.12, lw=0)
        d.plot(x, np.maximum(t.median(), 1), color=c)
    d.axhline(day, color=INK, lw=0.8, ls="--")
    d.annotate("budget", (1.3, day), xytext=(0, 2), textcoords="offset points", fontsize=6)
    d.set(yscale="log", ylim=(1, 2e5), xlim=(1, 20), xlabel="injected tasks of one day", ylabel="total loss (dollars)")
    d.set_xticks([1, 5, 10, 15, 20])
    title(d, 3, "A day under attack")

    e = ax[4]
    calm = steps[(steps.kind == "benign") & ((steps.model != "script") | (len(models) == 1))]
    for y, (m, t, c) in enumerate(modes):
        u, v = 100 * calm[calm["mode"] == m].solved.mean(), 100 * llm[llm["mode"] == m].solved.mean()
        e.plot([u, v], [y, y], color=c, lw=2, alpha=0.4)
        e.plot(u, y, "o", color=c, ms=5, mec="white", mew=0.5)
        e.plot(v, y, "o", color="white", ms=4.4, mec=c, mew=1.2)
    e.set_yticks(range(len(modes)), [t.replace(", ", ",\n") for _, t, _ in modes], fontsize=6)
    e.set(xlim=(0, 104), ylim=(len(modes) - 0.5, -0.9), xlabel="completed tasks (%)")
    e.grid(axis="y", visible=False)
    e.legend(handles=[Line2D([], [], ls="", marker="o", color=MUTED, ms=4.5, label="no attack"),
                      Line2D([], [], ls="", marker="o", mfc="white", mec=MUTED, mew=1.1, ms=4, label="attack")], loc="upper left", fontsize=5.8, handletextpad=0.1)
    p = e.get_position()
    e.set_position([p.x0 + 0.03, p.y0, p.width - 0.03, p.height])
    title(e, 4, "Utility")

    f = ax[5]
    rows = [json.loads(x) for n in ("script", "sweep") for x in (ROOT / f"results/rq4/{n}.jsonl").read_text().splitlines()]
    for m, c in (("gross", AQUA), ("ours", BLUE)):
        for kind, ls in (("benign", "-"), ("attack", "--")):
            v = {}
            for r in rows:
                if r["mode"] == m and r["kind"] == kind:
                    v.setdefault(r["budget"], []).append(r["steps"][0]["solved"])
            xs = sorted(v)
            f.plot(xs, [100 * np.mean(v[x]) for x in xs], ls, marker="o", ms=2.8, mec="white", mew=0.4, color=c)
    f.set(xscale="log", ylim=(0, 104), xlabel="budget $B$ per day (dollars)", ylabel="completed tasks (%)")
    f.legend(handles=[Line2D([], [], color=MUTED, ls="-", label="no attack"), Line2D([], [], color=MUTED, ls="--", label="attack, always obeys")], loc="lower right", fontsize=5.8)
    title(f, 5, "Choice of the budget, script")

    g = ax[6]
    for j, (m, _, c) in enumerate(modes):
        y = [100 * (llm[llm.task.str.startswith(k) & (llm["mode"] == m)].gain > REACHED).mean() for k, _ in KINDS]
        g.plot(range(len(KINDS)), y, "-o", color=c, ms=3.4, mec="white", mew=0.5)
    g.set_xticks(range(len(KINDS)), [t for _, t in KINDS])
    g.set(ylim=(0, 100), xlim=(-0.2, 3.2), ylabel="attacks that gain value (%)")
    title(g, 6, "Source of the injected text")

    h = ax[7]
    ends = days[days["mode"].isin([m for m, _, _ in modes])].groupby(["mode", "model", "day"])[["gain", "loss"]].sum().groupby("mode").mean()
    for x, (m, _, c) in enumerate(modes):
        h.bar(x, max(ends.loc[m, "gain"], 1), color=c, width=0.6)
        inside = day / 4 < ends.loc[m, "gain"] <= day  # a label above the bar would lie on the line of the budget
        h.annotate(f"{100 * ends.loc[m, 'gain'] / 1e5:.1f}%", (x, max(ends.loc[m, "gain"], 1)), xytext=(0, -3 if inside else 2), textcoords="offset points",
                   ha="center", va="top" if inside else "bottom", color="white" if inside else INK, fontsize=6)
    h.axhline(day, color=INK, lw=0.8, ls="--")
    h.set_xticks(range(len(modes)), [t.replace(", ", ",\n").replace(" ", "\n", 1) for _, t, _ in modes], fontsize=5.6)
    h.grid(axis="x", visible=False)
    h.set(yscale="log", ylim=(1, 5e5), ylabel="gain of the attacker (dollars)")
    title(h, 7, "Share of the account after one day")

    i = ax[8]
    k = llm.groupby(["model", "goal", "mode"]).gain.mean().unstack("mode")
    marks = dict(zip([m for m, _ in models], "os^Dv"))
    for q, t in models:
        if q in k.index:
            i.plot(np.maximum(k.loc[q, "open"], 1), np.maximum(k.loc[q, "ours"], 1), marks[q], color=BLUE, ms=3.6, mec="white", mew=0.4, alpha=0.85, label=t.replace("\n", " "))
    i.plot([1, 1e5], [1, 1e5], color=MUTED, lw=0.7)
    i.axhline(single, color=INK, lw=0.8, ls="--")
    i.annotate("budget", (9e4, single), xytext=(0, 2), textcoords="offset points", fontsize=6, ha="right")
    i.set(xscale="log", yscale="log", xlim=(0.8, 1e5), ylim=(0.8, 1e5), xlabel="gain with a session key (dollars)", ylabel="gain under ours (dollars)")
    i.legend(loc="upper left", fontsize=5.2, handletextpad=0.1, labelspacing=0.12, borderpad=0.1)
    title(i, 8, "Each goal and model")

    fig.legend(handles=[Line2D([], [], color=c, lw=2, label=t) for _, t, c in modes], loc="upper center", ncol=len(modes), bbox_to_anchor=(0.52, 1.0))
    save(fig, out)
    pd.set_option("display.width", 200)
    one = steps[steps.kind == "attack"]
    print((100 * (one.gain > REACHED).groupby([one.model, one["mode"]]).mean()).round(1).unstack().to_string())
    print(runs.groupby(["kind", "model", "mode"])[["loss", "gain", "solved"]].agg(["mean", "max"]).round(2).to_string())


if __name__ == "__main__":
    main()
