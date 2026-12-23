"""Reads the complete round history of Chainlink feeds through Multicall3 at the latest block.

Every aggregator keeps its past rounds in storage, so no archive node is needed.
Output: dataset/feeds/<chain>_<feed>.csv.gz with one row per round.
"""
import argparse
import datetime as dt
import pathlib
import time

import pandas as pd
import requests
from Crypto.Hash import keccak
from eth_abi import decode, encode

OUT = pathlib.Path(__file__).resolve().parents[1] / "dataset" / "feeds"
MULTICALL = "0xcA11bde05977b3631167028862bE2a173976CA11"
RPC = {
    "ethereum": ["https://ethereum-rpc.publicnode.com", "https://eth.drpc.org", "https://eth.llamarpc.com"],
    "base": ["https://mainnet.base.org", "https://base-rpc.publicnode.com", "https://base.drpc.org"],
    "arbitrum": ["https://arb1.arbitrum.io/rpc", "https://arbitrum-one-rpc.publicnode.com", "https://arbitrum.drpc.org"],
}
# proxy addresses; `description()` is compared with the name before any data is read
FEEDS = [
    ("ethereum", "ETH / USD", "0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419"),
    ("ethereum", "BTC / USD", "0xF4030086522a5bEEa4988F8cA5B36dbC97BeE88c"),
    ("ethereum", "LINK / USD", "0x2c1d072e956AFFC0D435Cb7AC38EF18d24d9127c"),
    ("ethereum", "USDC / USD", "0x8fFfFfd4AfB6115b954Bd326cbe7B4BA576818f6"),
    ("arbitrum", "ETH / USD", "0x639Fe6ab55C921f74e7fac1ee960C0B6293ba612"),
    ("arbitrum", "BTC / USD", "0x6ce185860a4963106506C203335A2910413708e9"),
    ("arbitrum", "LINK / USD", "0x86E53CF1B870786351Da77A57575e79CB55812CB"),
    ("base", "ETH / USD", "0x71041dddad3595F9CEd3DcCFBe3D1F4b0a16Bb70"),
    ("base", "BTC / USD", "0x64c911996D3c6aC71f9b455B1E8E7266BcbD848F"),
]


def selector(sig):
    h = keccak.new(digest_bits=256)
    h.update(sig.encode())
    return h.digest()[:4]


class Chain:
    def __init__(self, name):
        self.urls = RPC[name]
        self.i = 0

    def call(self, to, data):
        last = None
        for attempt in range(12):
            url = self.urls[self.i % len(self.urls)]
            try:
                r = requests.post(
                    url,
                    json={"jsonrpc": "2.0", "id": 1, "method": "eth_call",
                          "params": [{"to": to, "data": "0x" + data.hex()}, "latest"]},
                    timeout=60,
                ).json()
                if "result" in r:
                    return bytes.fromhex(r["result"][2:])
                last = r.get("error")
            except (requests.RequestException, ValueError) as e:
                last = e
            self.i += 1
            time.sleep(min(20, 1.5**attempt))
        raise RuntimeError(f"eth_call failed: {last}")

    def multicall(self, calls):
        """aggregate3 with allowFailure; returns a list of bytes or None."""
        data = selector("aggregate3((address,bool,bytes)[])") + encode(
            ["(address,bool,bytes)[]"], [[(t, True, d) for t, d in calls]]
        )
        res = decode(["(bool,bytes)[]"], self.call(MULTICALL, data))[0]
        return [b if ok and len(b) else None for ok, b in res]


def fetch(chain, name, proxy, start, batch):
    desc = decode(["string"], chain.call(proxy, selector("description()")))[0]
    if desc.replace(" ", "") != name.replace(" ", ""):
        raise RuntimeError(f"{proxy} is {desc!r}, expected {name!r}")
    dec = decode(["uint8"], chain.call(proxy, selector("decimals()")))[0]
    phase = decode(["uint16"], chain.call(proxy, selector("phaseId()")))[0]
    rows = []
    while phase > 0:
        agg = decode(["address"], chain.call(proxy, selector("phaseAggregators(uint16)") + encode(["uint16"], [phase])))[0]
        try:
            hi = decode(["uint256"], chain.call(agg, selector("latestRound()")))[0]
        except Exception:
            break
        done = False
        while hi > 0 and not done:
            ids = list(range(max(1, hi - batch + 1), hi + 1))
            # aggregators refuse reads from other contracts, so past rounds are read through the public proxy
            calls = [(proxy, selector("getRoundData(uint80)") + encode(["uint80"], [(phase << 64) | i])) for i in ids]
            out = chain.multicall(calls)
            lost = [k for k, b in enumerate(out) if b is None]
            if lost:
                for k, b in zip(lost, chain.multicall([calls[k] for k in lost])):
                    out[k] = b
            got = [(phase, i, *decode(["uint80", "int256", "uint256", "uint256", "uint80"], b)[1:4])
                   for i, b in zip(ids, out) if b]
            got = [g for g in got if g[4] > 0]
            if not got:
                raise RuntimeError(f"no readable round in phase {phase}, rounds {ids[0]} to {ids[-1]}")
            rows += got
            done = min(g[4] for g in got) < start
            hi -= batch
        if done:
            break
        phase -= 1
    d = pd.DataFrame(rows, columns=["phase", "round", "answer", "started_at", "updated_at"])
    d = d[d.updated_at >= start].sort_values(["updated_at", "phase", "round"]).reset_index(drop=True)
    if d.empty:
        raise RuntimeError("no round after the start date")
    d["answer"] = d["answer"].astype(object)
    return d, dec


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--start", default="2025-11-30")
    ap.add_argument("--batch", type=int, default=400)
    a = ap.parse_args()
    start = int(dt.datetime.fromisoformat(a.start).replace(tzinfo=dt.timezone.utc).timestamp())
    OUT.mkdir(parents=True, exist_ok=True)
    chains = {}
    failed = []
    for cname, name, proxy in FEEDS:
        f = OUT / f"{cname}_{name.replace(' / ', '-')}.csv.gz"
        if f.exists():
            continue
        c = chains.setdefault(cname, Chain(cname))
        try:
            d, dec = fetch(c, name, proxy, start, a.batch)
        except Exception as e:  # report and go on with the other feeds
            failed.append((cname, name, str(e)))
            print("FAILED", cname, name, e, flush=True)
            continue
        d.insert(0, "decimals", dec)
        d.to_csv(f, index=False)
        print(cname, name, len(d), "rounds", pd.to_datetime(d.updated_at.iloc[0], unit="s"),
              pd.to_datetime(d.updated_at.iloc[-1], unit="s"), flush=True)
    if failed:
        raise SystemExit(f"{len(failed)} feeds failed")


if __name__ == "__main__":
    main()
