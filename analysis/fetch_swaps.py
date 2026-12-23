"""Extracts swaps between tracked assets from the public Ethereum dataset on AWS.

A swap is a successful transaction after which its sender holds less of one tracked asset and more of another.
Native currency that the sender pays counts as an outflow. Native currency that the sender receives comes from
an internal call, which the tables do not show, so swaps into it are not part of the data.
Output: dataset/swaps/<day>.csv.gz with the change of every asset in whole tokens and a hash of the sender.
"""
import argparse
import hashlib
import pathlib
import re

import fsspec
import numpy as np
import pandas as pd
import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.parquet as pq
import requests

OUT = pathlib.Path(__file__).resolve().parents[1] / "dataset" / "swaps"
BUCKET = "https://aws-public-blockchain.s3.us-east-2.amazonaws.com/"
TOKENS = {
    "0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2": ("ETH", 18),
    "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48": ("USDC", 6),
    "0xdac17f958d2ee523a2206206994597c13d831ec7": ("USDT", 6),
    "0x2260fac5e5542a773aa44fbcfedf7c193bc2c599": ("BTC", 8),
    "0x514910771af9ca656af840dff83e8264ecf986ca": ("LINK", 18),
}
ASSETS = ["USDC", "USDT", "ETH", "BTC", "LINK"]


def parts(table, day):
    q = {"list-type": 2, "prefix": f"v1.0/eth/{table}/date={day}/"}
    keys = re.findall("<Key>([^<]*parquet)", requests.get(BUCKET, params=q, timeout=60).text)
    assert keys, (table, day)
    for k in keys:
        # large blocks, since the columns are read as a whole
        yield pq.ParquetFile(fsspec.open(BUCKET + k, block_size=2**24).open(), pre_buffer=True)


def transfers(day):
    out = []
    want = pa.array(list(TOKENS))
    for f in parts("token_transfers", day):
        for g in range(f.num_row_groups):
            token = f.read_row_group(g, columns=["token_address"]).column(0)
            mask = pc.is_in(token, value_set=want)
            if pc.sum(mask).as_py():
                cols = ["token_address", "from_address", "to_address", "value", "transaction_hash", "block_timestamp"]
                out.append(f.read_row_group(g, columns=cols).filter(mask))
    return pa.concat_tables(out)


def senders(day, hashes):
    out = []
    for f in parts("transactions", day):
        for g in range(f.num_row_groups):
            t = f.read_row_group(g, columns=["hash", "from_address", "value", "receipt_status"])
            out.append(t.filter(pc.and_(pc.is_in(t["hash"], value_set=hashes), pc.equal(t["receipt_status"], 1))))
    return pa.concat_tables(out).to_pandas()


def swaps(day):
    t = transfers(day)
    tx = senders(day, pc.unique(t["transaction_hash"]))
    d = t.to_pandas().merge(tx, left_on="transaction_hash", right_on="hash", suffixes=("", "_tx"))
    me = d.from_address_tx.str[-40:]
    sign = (d.to_address.str[-40:] == me).astype(int) - (d.from_address.str[-40:] == me).astype(int)
    name = d.token_address.map({k: v[0] for k, v in TOKENS.items()})
    unit = d.token_address.map({k: 10.0 ** v[1] for k, v in TOKENS.items()})
    d = d.assign(asset=name, change=sign * d.value / unit)
    w = d.pivot_table(index="transaction_hash", columns="asset", values="change", aggfunc="sum", fill_value=0.0)
    w = w.reindex(columns=ASSETS, fill_value=0.0)
    info = d.groupby("transaction_hash").agg(time=("block_timestamp", "first"), sender=("from_address_tx", "first"), paid=("value_tx", "first"))
    w["ETH"] -= info.paid / 1e18
    w = w.join(info)
    x = w[ASSETS].to_numpy()
    w = w[(x < 0).any(axis=1) & (x > 0).any(axis=1)]
    out = w[ASSETS].map(lambda v: f"{v:.10g}")
    out.insert(0, "time", w.time.astype("datetime64[s]").astype(np.int64))
    out.insert(1, "account", [hashlib.sha256(s.encode()).hexdigest()[:12] for s in w.sender])
    return out.sort_values("time")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("start")
    ap.add_argument("days", type=int)
    a = ap.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    for day in pd.date_range(a.start, periods=a.days).strftime("%Y-%m-%d"):
        path = OUT / f"{day}.csv.gz"
        if not path.exists():
            s = swaps(day)
            s.to_csv(path, index=False)
            print(day, len(s), "swaps", s.account.nunique(), "accounts", flush=True)


if __name__ == "__main__":
    main()
