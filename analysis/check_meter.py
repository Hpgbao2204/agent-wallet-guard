"""Second implementation of the meter in exact rational arithmetic, compared with the contract.

Reads results/rq2/meter_cases.csv, which the test `test_writeMeterCases` writes. For every case it checks
  1. beta_y <= charge < beta_y + the rounding term of Proposition "Fixed-point error",
  2. charge >= c*, the least sound charge, from the linear program over the price set,
  3. turnover >= its exact value, up to the 18 digits of the constants.
"""
import csv
import math
import pathlib
from fractions import Fraction as F

import numpy as np
from scipy.optimize import linprog

ROOT = pathlib.Path(__file__).resolve().parents[1]
WAD = 10**18
DEC = [6, 6, 18, 18]  # USDC, USDT, WETH, wstETH
EPS = [0.005, 0.005, 0.01, 0.01]
UP = 0.001  # band of both ratio constraints
RATIOS = [(3, 2), (0, 1)]  # p_k <= r p_l


def exp_wad(x):
    """exp(x) as an exact fraction with an error below 1e-40."""
    x, term, s = F(x).limit_denominator(10**6), F(1), F(1)
    for i in range(1, 25):
        term *= x / i
        s += term
    return s


HI, LO = [exp_wad(e) for e in EPS], [exp_wad(-e) for e in EPS]
R_UP = exp_wad(UP)


def exact(d, y, price, rho):
    """beta_y, turnover, and the values used in the error term, in 1e-18 units of account."""
    unit = [F(price[k] * WAD, 10 ** (DEC[k] + 8)) for k in range(4)]  # value of one smallest unit
    ratio = [F(rho, 10**8) * R_UP * F(10 ** DEC[2], 10 ** DEC[3]), F(price[0], price[1]) * R_UP]
    z = [F(v) for v in d]
    netted = F(0)
    for (k, l), amount, r in zip(RATIOS, y, ratio):
        z[k] += amount
        z[l] -= amount * r
        netted += amount * r * unit[l] * HI[l]
    out = sum(-z[k] * unit[k] * HI[k] for k in range(4) if z[k] < 0)
    inn = sum(z[k] * unit[k] * LO[k] for k in range(4) if z[k] > 0)
    slack = 4 + sum(unit[l] * HI[l] for (_, l), amount in zip(RATIOS, y) if amount)
    return max(F(0), out - inn), out + inn + netted, slack, unit, ratio


def least(d, unit, ratio):
    """c* = max(0, max_{pi in U} -<pi, d>), solved in relative prices for numerical stability."""
    v = np.array([float(d[k] * unit[k]) for k in range(4)])
    a = np.zeros((2, 4))
    for i, (k, l) in enumerate(RATIOS):
        a[i, k], a[i, l] = 1, -float(ratio[i] * unit[l] / unit[k])
    scale = max(1.0, np.abs(v).max())
    res = linprog(v / scale, A_ub=a, b_ub=[0, 0], bounds=[(math.exp(-e), math.exp(e)) for e in EPS], method="highs")
    assert res.status == 0
    return max(0.0, -res.fun * scale), scale


def main():
    n = positive = with_cert = 0
    worst = 0.0
    for row in csv.DictReader(open(ROOT / "results/rq2/meter_cases.csv")):
        d = [int(row[f"d{k}"]) for k in range(4)]
        y = [int(row["y0"]), int(row["y1"])]
        price = [int(row[f"p{k}"]) for k in range(4)]
        charge, turnover = int(row["charge"]), int(row["turnover"])
        beta, theta, slack, unit, ratio = exact(d, y, price, int(row["rho"]))
        # the constants of the contract have 18 digits, which adds a relative error to every product
        tol = slack + theta * F(40, WAD) + 1
        assert beta <= charge < beta + tol, (n, float(charge - beta), float(tol))
        assert theta * (1 - F(40, WAD)) <= turnover
        c, scale = least(d, unit, ratio)
        assert charge >= c - 1e-9 * scale, (n, charge, c)
        worst = max(worst, float((charge - beta) / tol))
        n, positive, with_cert = n + 1, positive + (charge > 0), with_cert + any(y)
    text = (f"cases {n}\nwith a positive charge {positive}\nwith a certificate {with_cert}\n"
            f"charges outside the interval 0\nlargest error as a share of the allowed error {worst:.3f}\n")
    (ROOT / "results/rq2/meter_check.txt").write_text(text)
    print(text)


if __name__ == "__main__":
    main()
