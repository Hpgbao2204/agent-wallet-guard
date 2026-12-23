"""RQ1: error of real feeds, calibrated bands on held-out data, and exposure of the spot meter.

Input:  dataset/feeds/*.csv.gz (rounds) and data/reference/*.npz (one-second prices).
Output: results/rq1/*.csv and results/rq1/series.npz, which plot_rq1.py draws.
"""
import argparse
import json
import pathlib

import numpy as np
import pandas as pd

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUT = ROOT / "results" / "rq1"
REF = {"ETH-USD": "ETHUSDC", "BTC-USD": "BTCUSDC", "LINK-USD": "LINKUSDC"}
DAY = 86400


def reference(symbol):
    parts = sorted((ROOT / "data" / "reference").glob(f"{symbol}-*.npz"))
    loaded = [np.load(p) for p in parts]
    t0 = int(loaded[0]["t0"])
    p = np.concatenate([x["price"] for x in loaded])
    p = pd.Series(p).ffill().bfill().to_numpy()
    return t0, np.log(p)


def feed(path):
    d = pd.read_csv(path, dtype={"answer": str})
    x = d.answer.map(int).to_numpy(dtype=float) / 10.0 ** d.decimals.iloc[0]
    keep = x > 0
    return d.updated_at.to_numpy()[keep], d.started_at.to_numpy()[keep], np.log(x[keep])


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


def trigger_delays(ref, t0, updated, value, delta):
    """Seconds between the first crossing of the threshold and the report that answers it, and the
    largest further move of the price in between."""
    delay, move = [], []
    for i in range(len(updated) - 1):
        a, b = updated[i] - t0, updated[i + 1] - t0
        if a < 0 or b >= len(ref) or b <= a:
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--train", type=float, default=2 / 3, help="part of the period used for calibration")
    ap.add_argument("--eta", type=float, default=0.01)
    a = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    refs, errs, meta, rows, cover, series = {}, {}, {}, [], [], {}
    comps, tails = [], []
    for path in sorted((ROOT / "dataset" / "feeds").glob("*.csv.gz")):
        name = path.name[:-7]
        chain, pair = name.split("_")
        if pair not in REF:
            continue
        if pair not in refs:
            refs[pair] = reference(REF[pair])
        t0, ref = refs[pair]
        up, start, val = feed(path)
        rep, idx = in_force(up, val, t0, len(ref))
        e = ref - rep
        ok = np.isfinite(e)
        e = np.where(ok, e, 0.0)
        ae = np.abs(e)
        beat, delta = threshold(up, val)
        delay, move = trigger_delays(ref, t0, up, val, delta)
        errs[name] = e
        cut = int(len(e) * a.train) // DAY * DAY
        # components of the parametric band, on the calibration part
        tr = (up >= t0) & (up < t0 + cut)
        obs = np.clip(start[tr] - t0, 0, len(ref) - 1).astype(int)
        rho = float(np.quantile(np.abs(val[tr] - ref[obs]), 0.999))
        tau = max(1, int(np.quantile(delay, 0.99)))
        r1 = np.diff(ref[:cut])
        qv = np.convolve(r1**2, np.ones(tau), "valid")
        v = float(np.quantile(qv, 0.9999))
        for length_h in (1, 6, 24, 24 * 7):
            length = length_h * 3600
            z_tr = session_maxima(ae[:cut], length)
            z_te = session_maxima(ae[cut:], length)
            reports = max(1, int(np.ceil(len(up[tr]) * length / cut)))
            for eta in (0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.3):
                par = delta + rho + np.sqrt(2 * v * np.log(2 * reports / eta))
                con = conformal(z_tr, eta)
                for kind, eps in (("advertised", delta), ("parametric", par), ("conformal", con), ("combined", max(par, con))):
                    cover.append((name, length_h, eta, kind, eps, float((z_te <= eps).mean()), len(z_te)))
                if length_h == 24 and eta == a.eta:
                    band = max(par, con) if np.isfinite(con) else par
                    comps.append((name, delta, rho, np.sqrt(2 * v * np.log(2 * reports / eta)), con, band))
                    exc = np.maximum(0, session_maxima(ae, DAY) - band)
                    tails += [(name, x) for x in exc]
        q = np.quantile(ae[ok], [0.5, 0.9, 0.99, 0.999, 0.9999])
        rows.append((name, len(up), beat, delta, *q, ae.max(), float((ae > delta).mean()), np.median(delay),
                     np.quantile(delay, 0.99), rho, tau))
        meta[name] = dict(t0=t0, cut=cut)
        grid = np.unique(np.r_[np.geomspace(1e-5, 0.2, 240)])
        srt = np.sort(ae[ok])
        series[f"ccdf_{name}"] = 1 - np.searchsorted(srt, grid, side="right") / len(srt)
        series["ccdf_x"] = grid
        series[f"daily_{name}"] = session_maxima(ae, DAY)
        series[f"delay_{name}"] = np.sort(delay)
        hour = (np.arange(len(ae)) + t0) // 3600 % 24
        series[f"hour_{name}"] = np.array([np.quantile(ae[hour == h], 0.99) for h in range(24)])
        age = np.where(idx >= 0, np.arange(t0, t0 + len(ae)) - up[np.maximum(idx, 0)], 0)
        bins = np.linspace(0, 1, 13) * np.quantile(age, 0.98)
        which = np.digitize(age, bins)
        series[f"age_x_{name}"] = (bins[1:] + bins[:-1]) / 2
        series[f"age_{name}"] = np.array(
            [[np.quantile(ae[which == b], qq) if (which == b).sum() > 100 else np.nan for qq in (0.5, 0.9, 0.99)]
             for b in range(1, 13)])
        # most stressed day
        day = int(np.argmax(series[f"daily_{name}"]))
        w = slice(max(0, day * DAY), (day + 1) * DAY)
        series[f"stress_ref_{name}"] = np.exp(ref[w][::20])
        series[f"stress_rep_{name}"] = np.exp(rep[w][::20])
        meta[name]["stress_day"] = str(pd.Timestamp(t0 + day * DAY, unit="s").date())
        print(name, "done", flush=True)

    # exposure of the spot meter: volatile asset against a stable one, and two volatile assets
    exposure = []
    for chain in ("ethereum", "arbitrum", "base"):
        have = {p: errs[f"{chain}_{p}"] for p in REF if f"{chain}_{p}" in errs}
        pairs = [(p, None) for p in have]
        if "ETH-USD" in have and "BTC-USD" in have:
            pairs.append(("ETH-USD", "BTC-USD"))
        for x, y in pairs:
            rel = have[x] - (have[y] if y else 0)
            label = f"{chain}_{x.split('-')[0]}/{y.split('-')[0] if y else 'USDC'}"
            days = len(rel) / DAY
            rel = rel[::12]  # one decision per block of the slowest chain
            for cost in (0.0, 0.0001, 0.0005, 0.001, 0.003):
                best = drain(rel, cost)
                runs = [(drain_online(rel, cost, th), th) for th in (0.0005, 0.001, 0.002, 0.003, 0.005)]
                (curve, trades), th = max(runs, key=lambda r: r[0][0][-1])
                exposure.append((label, cost, best / days, curve[-1] / days, th, trades / days))
                if cost == 0.0005:
                    series[f"drain_{label}"] = curve[::300]
            print(label, "exposure done", flush=True)

    pd.DataFrame(rows, columns="feed rounds heartbeat delta p50 p90 p99 p999 p9999 max above_delta delay50 delay99 rho tau".split()).to_csv(OUT / "feeds.csv", index=False)
    pd.DataFrame(cover, columns="feed hours eta band eps coverage sessions".split()).to_csv(OUT / "coverage.csv", index=False)
    pd.DataFrame(comps, columns="feed delta rho move conformal band".split()).to_csv(OUT / "bands.csv", index=False)
    pd.DataFrame(tails, columns=["feed", "excess"]).to_csv(OUT / "excess.csv", index=False)
    pd.DataFrame(exposure, columns="pair cost best_per_day online_per_day theta trades_per_day".split()).to_csv(OUT / "exposure.csv", index=False)
    np.savez_compressed(OUT / "series.npz", **series)
    (OUT / "meta.json").write_text(json.dumps(meta, indent=1))


if __name__ == "__main__":
    main()
