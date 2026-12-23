"""RQ3: replays swaps of real accounts under each limit, and compares market losses with Theorem 8.

Input:  dataset/swaps/*.csv.gz, dataset/feeds/ethereum_*.csv.gz, results/rq1 (bands), data/reference.
Output: results/rq3/*.csv.
"""
import json
import pathlib

import numpy as np
import pandas as pd

import rq1

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUT = ROOT / "results" / "rq3"
ASSETS = ["USDC", "USDT", "ETH", "BTC", "LINK"]
T = 86400
SLOTS = 24
STABLE_BAND = 0.005  # assumed, since the reference prices are themselves quoted in USDC
MIN_USD = 1.0  # dust
LIMITS = ("gross", "ours", "spot", "per_op")


def reports(times):
    """Chainlink reports on Ethereum in force at the given times; USDT is taken at one dollar."""
    p = np.ones((len(times), len(ASSETS)))
    for k, a in enumerate(ASSETS):
        if a == "USDT":
            continue
        up, _, val, overlaps = rq1.feed(ROOT / "dataset" / "feeds" / f"ethereum_{a}-USD.csv.gz")
        assert not any(lo <= times.max() and hi >= times.min() for lo, hi in overlaps), a
        p[:, k] = np.exp(val[np.searchsorted(up, times, side="right") - 1])
    return p


def bands(scale=1.0):
    """One scale for all volatile assets, from Proposition 4 at 1% per day on data before the replay."""
    cov = pd.read_csv(ROOT / "results/rq1/coverage.csv")
    r = cov[(cov.feed == "ethereum_all") & (cov.hours == 24) & (cov.eta == 0.01)].eps.iloc[0]
    delta = pd.read_csv(ROOT / "results/rq1/feeds.csv").set_index("feed").delta
    return scale * np.array([STABLE_BAND, STABLE_BAND] + [r * delta[f"ethereum_{a}-USD"] for a in ("ETH", "BTC", "LINK")])


def charges(value, eps):
    """Charge of every operation under every limit; `value` is the change at oracle prices."""
    out, inn = np.maximum(-value, 0), np.maximum(value, 0)
    return {
        "gross": (out * np.exp(eps)).sum(1),
        "ours": np.maximum(0, (out * np.exp(eps)).sum(1) - (inn * np.exp(-eps)).sum(1)),
        "spot": np.maximum(0, (out - inn).sum(1)),
        "per_op": (out * np.exp(eps)).sum(1),
    }


def ring_need(slot, account, c, m):
    """Smallest budget per account that refuses nothing: the largest sum over m + 1 consecutive slots."""
    order = np.lexsort((slot, account))
    slot, account, c = slot[order], account[order], c[order]
    total = np.r_[0, np.cumsum(c)]
    key = account.astype(np.int64) * 10**7 + (slot - slot.min())
    first = np.searchsorted(key, np.maximum(key - m, account.astype(np.int64) * 10**7), side="left")
    s = total[1:] - total[first]
    return np.maximum.reduceat(s, np.flatnonzero(np.r_[True, np.diff(account) != 0]))


def replay(slot, starts, c, budget, m, window=True):
    """Marks the operations that a limit refuses. Refused operations are skipped and not charged."""
    if not window:
        return c > budget
    refused = np.zeros(len(c), bool)
    for a, b in zip(starts[:-1], starts[1:]):
        if c[a:b].sum() <= budget:
            continue
        lo, used = a, 0.0
        for i in range(a, b):
            while slot[lo] < slot[i] - m:
                used -= 0.0 if refused[lo] else c[lo]
                lo += 1
            if used + c[i] > budget:
                refused[i] = True
            else:
                used += c[i]
    return refused


def wealth():
    """Market loss of one day for holders of one dollar in ETH or USDC, against Freedman's bound."""
    t0, ref = rq1.reference("ETHUSDC")
    p = np.exp(ref[: len(ref) // T * T].reshape(-1, T)[:, ::300])  # every five minutes
    ret = np.diff(p, axis=1) / p[:, :-1]
    rng = np.random.default_rng(1)
    hold = {
        "hold": np.ones_like(ret),
        "random": rng.integers(0, 2, ret.shape).astype(float),
        "momentum": np.c_[np.ones(len(ret)), ret[:, :-1] > 0],
        "reversal": np.c_[np.ones(len(ret)), ret[:, :-1] < 0],
    }
    v = np.quantile((ret**2).sum(1), 1.0)
    b = np.abs(ret).max()
    x = np.linspace(0, 0.2, 81)
    rows = []
    for name, h in hold.items():
        y = (h * ret).sum(1)  # additive, as in the theorem, with one dollar of holdings
        rows += [(name, z, float((y <= -z).mean())) for z in x]
    rows += [("bound", z, float(np.exp(-(z**2) / (2 * (v + b * z / 3))))) for z in x]
    pd.DataFrame(rows, columns=["strategy", "x", "tail"]).to_csv(OUT / "wealth.csv", index=False)
    return dict(v=float(v), b=float(b), days=len(ret))


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    files = sorted((ROOT / "dataset" / "swaps").glob("*.csv.gz"))
    d = pd.concat([pd.read_csv(f) for f in files], ignore_index=True)
    total = len(d)
    value = d[ASSETS].to_numpy() * reports(d.time.to_numpy())
    out, inn = np.maximum(-value, 0).sum(1), np.maximum(value, 0).sum(1)
    # swaps whose report is far from the execution are kept; only dust is removed
    keep = (out >= MIN_USD) & (inn >= MIN_USD)
    d, value = d[keep].reset_index(drop=True), value[keep]
    d["acc"] = pd.factorize(d.account)[0]
    order = np.lexsort((d.time, d.acc))
    d, value = d.iloc[order].reset_index(drop=True), value[order]
    out, inn = np.maximum(-value, 0).sum(1), np.maximum(value, 0).sum(1)
    acc, time = d.acc.to_numpy(), d.time.to_numpy()
    starts = np.r_[np.flatnonzero(np.r_[True, np.diff(acc) != 0]), len(d)]
    slot = time // (T // SLOTS)
    eps = bands()
    c = charges(value, eps)

    # operations with one asset on each side
    sold, bought = value.argmin(1), value.argmax(1)
    pair = np.array([f"{ASSETS[i]}/{ASSETS[j]}" for i, j in zip(np.minimum(sold, bought), np.maximum(sold, bought))])
    pd.DataFrame({"pair": pair, "notional": out, "slippage": 1 - inn / out, "ours": c["ours"], "gross": c["gross"]}).to_csv(
        OUT / "operations.csv.gz", index=False, float_format="%.6g")

    need = {k: ring_need(slot, acc, c[k], SLOTS) for k in ("gross", "ours", "spot")}
    need["per_op"] = np.maximum.reduceat(c["per_op"], starts[:-1])
    n_ops = np.diff(starts)
    pd.DataFrame({"operations": n_ops, "volume": np.add.reduceat(out, starts[:-1]), **need}).to_csv(
        OUT / "accounts.csv.gz", index=False, float_format="%.6g")

    rows = []
    for budget in np.geomspace(10, 1e6, 26):
        for k in LIMITS:
            r = replay(slot, starts, c[k], budget, SLOTS, window=k != "per_op")
            rows.append((k, budget, r.mean(), out[r].sum() / out.sum(), np.mean(np.add.reduceat(r, starts[:-1]) > 0)))
    pd.DataFrame(rows, columns="limit budget refused refused_value accounts_hit".split()).to_csv(OUT / "refusals.csv", index=False)

    # advantage as a function of the band; the theory line uses the median swap
    rows = []
    for scale in (0.05, 0.1, 0.2, 0.35, 0.5, 0.75, 1, 1.5, 2, 3):
        x = charges(value, bands(scale))
        g = ring_need(slot, acc, x["gross"], SLOTS) / np.maximum(ring_need(slot, acc, x["ours"], SLOTS), 1e-9)
        rows.append((bands(scale)[2], *np.quantile(g, [0.1, 0.25, 0.5, 0.75, 0.9])))
    pd.DataFrame(rows, columns="band q10 q25 q50 q75 q90".split()).to_csv(OUT / "band.csv", index=False)

    # number of slots: budget that a coarser ring needs in excess of an exact sliding window
    rows = []
    fine = ring_need(time, acc, c["ours"], T - 1)
    for m in (1, 2, 3, 6, 12, 24, 48, 96):
        x = ring_need(time // (T // m), acc, c["ours"], m) / np.maximum(fine, 1e-9)
        active = (n_ops >= 10) & (fine > 1e-6)
        rows.append((m, x[active].mean(), np.quantile(x[active], 0.9), np.quantile(x[active], 0.99)))
    pd.DataFrame(rows, columns="slots mean q90 q99".split()).to_csv(OUT / "slots.csv", index=False)

    ratio = need["gross"] / np.maximum(need["ours"], 1e-9)
    info = dict(days=len(files), raw_swaps=total, swaps=len(d), accounts=len(n_ops), active_accounts=int((n_ops >= 10).sum()),
                volume=float(out.sum()), eps=dict(zip(ASSETS, eps.round(5).tolist())), median_notional=float(np.median(out)),
                median_slippage=float(np.median(1 - inn / out)), ratio_quantiles=np.quantile(ratio, [0.1, 0.25, 0.5, 0.75, 0.9]).tolist(),
                wealth=wealth())
    (OUT / "info.json").write_text(json.dumps(info, indent=1))
    print(json.dumps(info, indent=1))


if __name__ == "__main__":
    main()
