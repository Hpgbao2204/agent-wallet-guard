"""Downloads one-second closing prices of Binance spot pairs and stores them on a regular grid."""
import argparse
import io
import pathlib
import time
import zipfile

import numpy as np
import pandas as pd
import requests

BUCKET = "https://s3-ap-northeast-1.amazonaws.com/data.binance.vision/data/spot/monthly/klines"
OUT = pathlib.Path(__file__).resolve().parents[1] / "data" / "reference"


def month(symbol, m):
    url = f"{BUCKET}/{symbol}/1s/{symbol}-1s-{m}.zip"
    for attempt in range(8):
        r = requests.get(url, timeout=300)
        if r.status_code < 500:
            break
        time.sleep(2**attempt)
    r.raise_for_status()
    with zipfile.ZipFile(io.BytesIO(r.content)) as z:
        raw = pd.read_csv(z.open(z.namelist()[0]), header=None, usecols=[0, 4], dtype={4: np.float64})
    t = raw[0].to_numpy()
    t = t // (1_000_000 if t[0] > 10**14 else 1_000)  # microseconds since 2025
    return t.astype(np.int64), raw[4].to_numpy()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("symbols", nargs="+")
    ap.add_argument("--start", default="2025-12")
    ap.add_argument("--end", default="2026-11")
    a = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    for s in a.symbols:
        for m in pd.period_range(a.start, a.end, freq="M"):
            f = OUT / f"{s}-{m}.npz"
            if f.exists():
                continue
            t, p = month(s, m)
            t0 = int(m.start_time.timestamp())
            grid = np.full(m.days_in_month * 86400, np.nan)
            grid[t - t0] = p
            np.savez_compressed(f, t0=t0, price=grid)
            print(s, m, f"{np.isnan(grid).mean():.5f} missing", flush=True)


if __name__ == "__main__":
    main()
