"""RQ1: error of real feeds, calibrated bands on held-out data, and exposure of the spot meter.

Input:  dataset/feeds/*.csv.gz (rounds) and data/reference/*.npz (one-second prices).
Output: results/rq1/*.csv and results/rq1/series.npz, which plot_rq1.py draws.
"""
import argparse
import json
import multiprocessing
import pathlib
from concurrent.futures import ProcessPoolExecutor

import numpy as np
import pandas as pd

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUT = ROOT / "results" / "rq1"
REF = ("ETH-USD", "BTC-USD", "LINK-USD")
DAY = 86400


def reference(symbol):
    parts = sorted((ROOT / "data" / "reference").glob(f"{symbol}-*.npz"))
    loaded = [np.load(p) for p in parts]
    t0 = int(loaded[0]["t0"])
    p = np.concatenate([x["price"] for x in loaded])
    p = pd.Series(p).ffill().bfill().to_numpy()
    return t0, np.log(p)


def feed(path):
    """Rounds in the order of time, and the intervals in which two aggregators reported at once.

    When a feed moves to a new aggregator, both write rounds for some days. A contract reads only one of
    them, and the history does not say when the proxy switched, so these intervals are left out.
    """
    d = pd.read_csv(path, dtype={"answer": str})
    d = d[d.answer.map(int) > 0]
    span = d.groupby("phase").updated_at.agg(["min", "max"]).sort_index().to_numpy()
    overlaps = [(int(b[0]), int(a[1])) for a, b in zip(span[:-1], span[1:]) if b[0] <= a[1]]
    keep = np.ones(len(d), bool)
    for lo, hi in overlaps:
        keep &= ~d.updated_at.between(lo, hi).to_numpy()
    d = d[keep].sort_values("updated_at", kind="stable")
    x = d.answer.map(int).to_numpy(dtype=float) / 10.0 ** d.decimals.iloc[0]
    return d.updated_at.to_numpy(), d.started_at.to_numpy(), np.log(x), overlaps


def valid_days(overlaps, t0, n):
    """Days without an overlap. The day after one is dropped too, so that a report is in force."""
    good = np.ones(n // DAY, bool)
    for lo, hi in overlaps:
        good[max(0, (lo - t0) // DAY) : max(0, (hi - t0) // DAY + 2)] = False
    return good


def take_days(x, good):
    return x[: len(good) * DAY].reshape(len(good), DAY)[good].ravel()


def in_force(updated, value, t0, n):
    """Report in force at the end of each second, nan before the first one."""
    idx = np.searchsorted(updated, np.arange(t0, t0 + n), side="right") - 1
    out = np.where(idx >= 0, value[np.maximum(idx, 0)], np.nan)
    return out, idx


def threshold(updated, value):
    """Heartbeat and deviation threshold as they show in the data."""
    gap = np.diff(updated)
    dev = np.abs(np.diff(value))
    beat = np.quantile(gap, 0.995)
    early = gap < 0.95 * beat
    # updates before the heartbeat are triggered by the price, so their deviations start at the threshold
    return float(beat), float(np.quantile(dev[early], 0.10)) if early.sum() > 50 else float("nan")


def trigger_delays(ref, t0, updated, value, delta, overlaps):
    """Seconds between the first crossing of the threshold and the report that answers it, and the
    largest further move of the price in between."""
    delay, move = [], []
    for i in range(len(updated) - 1):
        a, b = updated[i] - t0, updated[i + 1] - t0
        if a < 0 or b >= len(ref) or b <= a or any(updated[i] < lo <= updated[i + 1] for lo, _ in overlaps):
            continue
        hit = np.flatnonzero(np.abs(ref[a : b + 1] - value[i]) >= delta)
        if len(hit) == 0:
            continue
        s = a + hit[0]
        delay.append(b - s)
        move.append(np.abs(ref[s : b + 1] - ref[s]).max())
    return np.array(delay), np.array(move)


def session_maxima(err, length):
    n = len(err) // length
    return err[: n * length].reshape(n, length).max(axis=1)


def conformal(z, eta):
    r = int(np.ceil((1 - eta) * (len(z) + 1)))
    return np.sort(z)[r - 1] if r <= len(z) else np.inf


def drain(rel, cost):
    """Largest total of log gains when the position alternates between two assets.

    A trade from a to b at time t gains rel[t] - cost, the reverse trade gains -rel[t] - cost.
    `best` is the optimum in hindsight. `online` trades whenever the gain exceeds a threshold that an
    attacker can choose in advance, and the best threshold of a small grid is reported.
    """
    # hindsight optimum by dynamic programming over direction changes
    in_a, in_b = 0.0, -np.inf
    x = rel[np.isfinite(rel)]
    # only local extremes matter; keep points where the sign of the slope changes
    keep = np.r_[True, np.diff(x) != 0]
    x = x[keep]
    s = np.sign(np.diff(x))
    ext = np.r_[True, s[1:] != s[:-1], True] if len(x) > 2 else np.ones(len(x), bool)
    x = x[ext]
    for v in x:
        in_a, in_b = max(in_a, in_b - v - cost), max(in_b, in_a + v - cost)
    return max(in_a, in_b)


def drain_online(rel, cost, theta):
    """Running total of the threshold strategy, sampled per second."""
    gain = np.zeros(len(rel))
    hi = np.flatnonzero(rel > theta)
    lo = np.flatnonzero(rel < -theta)
    t, side, trades = -1, 0, 0
    while True:
        arr = hi if side == 0 else lo
        k = np.searchsorted(arr, t + 1)
        if k >= len(arr):
            break
        t = arr[k]
        gain[t] = abs(rel[t]) - cost
        side ^= 1
        trades += 1
    return np.cumsum(gain), trades


ETAS = (0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.3)
HOURS = (1, 6, 24, 24 * 7)
REFS = {}


def errors(name):
    """ln(p / report) at every second, nan without a report, and the days that can be used."""
    up, start, val, overlaps = feed(ROOT / "dataset" / "feeds" / f"{name}.csv.gz")
    t0, ref = REFS[name.split("_")[1]]
    rep, idx = in_force(up, val, t0, len(ref))
    return ref - rep, valid_days(overlaps, t0, len(ref)), (up, start, val, overlaps, rep, idx)


def study_feed(name, train, eta0):
    """Error, components of the band, and held-out coverage of one feed."""
    full, good, (up, start, val, overlaps, rep, idx) = errors(name)
    t0, ref = REFS[name.split("_")[1]]
    n = len(ref)
    age = take_days(np.where(idx >= 0, np.arange(t0, t0 + n) - up[np.maximum(idx, 0)], 0), good)
    clock = take_days(np.arange(t0, t0 + n), good)
    e = take_days(full, good)
    assert np.isfinite(e).mean() > 0.9999, name
    ae = np.abs(np.nan_to_num(e))
    beat, delta = threshold(up, val)
    delay, _ = trigger_delays(ref, t0, up, val, delta, overlaps)
    cut = int(len(e) * train) // DAY * DAY
    t_cut = int(clock[cut])
    # components of the band of Theorem 5, on the calibration part
    tr = (up >= t0) & (up < t_cut)
    obs = np.clip(start[tr] - t0, 0, n - 1).astype(int)
    rho = float(np.quantile(np.abs(val[tr] - ref[obs]), 0.999))
    tau = max(1, int(np.quantile(delay, 0.99)))
    total = np.r_[0, np.cumsum(np.diff(ref[: t_cut - t0]) ** 2)]
    v = float(np.quantile(total[tau:] - total[:-tau], 0.9999))
    cover, band, tail, series = [], None, None, {}
    for hours in HOURS:
        length = hours * 3600
        z_tr, z_te = session_maxima(ae[:cut], length), session_maxima(ae[cut:], length)
        reports = max(1, int(np.ceil(tr.sum() * length / cut)))
        for eta in ETAS:
            move = np.sqrt(2 * v * np.log(2 * reports / eta))
            free = conformal(z_tr, eta)
            for kind, eps in (("advertised", delta), ("parametric", delta + rho + move), ("free", free)):
                cover.append((name, hours, eta, kind, eps, float((z_te <= eps).mean()), len(z_te)))
            if hours == 24 and eta == eta0:
                band = (name, delta, rho, move, free)
                tail = [(name, x) for x in np.maximum(0, z_te - free)]
    q = np.quantile(ae, [0.5, 0.9, 0.99, 0.999, 0.9999])
    row = (name, len(up), beat, delta, *q, ae.max(), float((ae > delta).mean()), np.median(delay),
           np.quantile(delay, 0.99), rho, tau, float(e.mean()))
    grid = np.geomspace(1e-5, 0.2, 240)
    series["ccdf_x"] = grid
    series[f"ccdf_{name}"] = 1 - np.searchsorted(np.sort(ae), grid, side="right") / len(ae)
    series[f"daily_{name}"] = session_maxima(ae, DAY)
    series[f"day_{name}"] = np.flatnonzero(good)
    series[f"delay_{name}"] = np.sort(delay)
    bins = np.linspace(0, 1, 13) * np.quantile(age, 0.98)
    which = np.digitize(age, bins)
    series[f"age_x_{name}"] = (bins[1:] + bins[:-1]) / 2
    series[f"age_{name}"] = np.array(
        [[np.quantile(ae[which == b], x) if (which == b).sum() > 100 else np.nan for x in (0.5, 0.9, 0.99)]
         for b in range(1, 13)])
    day = int(np.flatnonzero(good)[np.argmax(series[f"daily_{name}"])])
    worst = int(np.nanargmax(np.abs(full[day * DAY : (day + 1) * DAY]))) + day * DAY
    w = slice(max(0, worst - 900), worst + 900)
    series[f"stress_ref_{name}"], series[f"stress_rep_{name}"] = np.exp(ref[w]), np.exp(rep[w])
    meta = dict(t0=t0, test_from=str(pd.Timestamp(t_cut, unit="s").date()), days=int(good.sum()),
                days_left_out=int((~good).sum()), worst=str(pd.Timestamp(t0 + worst, unit="s")))
    return row, cover, band, tail, series, meta


def study_joint(chain, names, train):
    """Proposition 4 for a policy that holds all assets of a chain, with one scale per feed."""
    parts = [errors(n) for n in names]
    good = np.logical_and.reduce([p[1] for p in parts])
    scaled = [np.abs(np.nan_to_num(take_days(p[0], good))) / threshold(p[2][0], p[2][2])[1] for p in parts]
    z = np.maximum.reduce(scaled)
    cut = int(len(z) * train) // DAY * DAY
    out = []
    for hours in HOURS:
        z_tr, z_te = session_maxima(z[:cut], hours * 3600), session_maxima(z[cut:], hours * 3600)
        for eta in ETAS:
            r = conformal(z_tr, eta)
            out.append((f"{chain}_all", hours, eta, "joint", r, float((z_te <= r).mean()), len(z_te)))
    return out


def study_pair(chain, x, y):
    """Exposure of the spot meter: a volatile asset against a stable one, or two volatile assets."""
    ex, gx, _ = errors(f"{chain}_{x}")
    ey, gy = (0, True) if y is None else errors(f"{chain}_{y}")[:2]
    rel = np.nan_to_num(take_days(ex - ey, gx & gy))
    label = f"{chain}_{x.split('-')[0]}/{y.split('-')[0] if y else 'USDC'}"
    days = len(rel) / DAY
    rel = rel[::12]  # one decision per block of the slowest chain
    out, series = [], {}
    for cost in (0.0, 0.0001, 0.0005, 0.001, 0.003):
        best = drain(rel, cost)
        runs = [(drain_online(rel, cost, th), th) for th in (0.0005, 0.001, 0.002, 0.003, 0.005)]
        (curve, trades), th = max(runs, key=lambda r: r[0][0][-1])
        out.append((label, cost, best / days, curve[-1] / days, th, trades / days))
        if cost == 0.0005:
            series[f"drain_{label}"] = curve[::300]
    return out, series


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--train", type=float, default=2 / 3, help="part of the period used for calibration")
    ap.add_argument("--eta", type=float, default=0.01)
    ap.add_argument("--quote", default="USDC", help="quote currency of the reference prices")
    ap.add_argument("--jobs", type=int, default=3)
    a = ap.parse_args()
    out = OUT if a.quote == "USDC" else OUT.with_name(f"rq1_{a.quote.lower()}")
    out.mkdir(parents=True, exist_ok=True)
    for pair in REF:
        REFS[pair] = reference(pair.split("-")[0] + a.quote)
    names = [p.name[:-7] for p in sorted((ROOT / "dataset" / "feeds").glob("*.csv.gz"))]
    names = [n for n in names if n.split("_")[1] in REF]
    chains = {c: [n for n in names if n.startswith(c)] for c in ("ethereum", "arbitrum", "base")}
    pairs = [(c, n.split("_")[1], None) for c in chains for n in chains[c]] + [(c, "ETH-USD", "BTC-USD") for c in chains]
    # the workers inherit the reference prices
    with ProcessPoolExecutor(a.jobs, mp_context=multiprocessing.get_context("fork")) as pool:
        feeds = [pool.submit(study_feed, n, a.train, a.eta) for n in names]
        joint = [pool.submit(study_joint, c, ns, a.train) for c, ns in chains.items()]
        exposure = [pool.submit(study_pair, *p) for p in pairs]
        feeds, joint, exposure = ([f.result() for f in x] for x in (feeds, joint, exposure))
    series = {}
    for f in feeds:
        series |= f[4]
    for x in exposure:
        series |= x[1]

    def table(rows, columns, name):
        pd.DataFrame(rows, columns=columns.split()).to_csv(out / name, index=False)

    table([f[0] for f in feeds], "feed rounds heartbeat delta p50 p90 p99 p999 p9999 max above_delta delay50 delay99 rho tau bias", "feeds.csv")
    table(sum((f[1] for f in feeds), []) + sum(joint, []), "feed hours eta band eps coverage sessions", "coverage.csv")
    table([f[2] for f in feeds], "feed delta rho move free", "bands.csv")
    table(sum((f[3] for f in feeds), []), "feed excess", "excess.csv")
    table(sum((x[0] for x in exposure), []), "pair cost best_per_day online_per_day theta trades_per_day", "exposure.csv")
    np.savez_compressed(out / "series.npz", **series)
    (out / "meta.json").write_text(json.dumps({f[0][0]: f[5] for f in feeds}, indent=1))


if __name__ == "__main__":
    main()
