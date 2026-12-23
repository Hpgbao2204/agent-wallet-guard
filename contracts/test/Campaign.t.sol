// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {World, ExpWad} from "./World.sol";
import {LossBound} from "../src/LossBound.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {GuardedAccount} from "../src/GuardedAccount.sol";
import "../src/Types.sol";
import "./mocks/Mocks.sol";
import "./variants/Variants.sol";

/// RQ2: the attacker holds the session key and maximizes max_W L(W) / B. The same attacks run against
/// every limit. Select with LIMIT, SEED, EVALS; results go to results/rq2/*.csv.
contract CampaignTest is World {
    uint256 internal limitId;
    string internal limitName;
    uint256[4] internal none;

    function deployLimit(uint256 id) internal {
        limitId = id;
        if (id == 0) (limitName, hook) = ("none", new NoLimit());
        if (id == 1) (limitName, hook) = ("per_op", new PerOperation());
        if (id == 2) (limitName, hook) = ("gross", new GrossOutflow());
        if (id == 3) (limitName, hook) = ("spot", new SpotNet());
        if (id == 4) (limitName, hook) = ("fixed_period", new FixedPeriod());
        if (id == 5) (limitName, hook) = ("ours", new LossBound());
        if (id == 6) (limitName, hook) = ("ours_no_allowance_rule", new NoAllowanceRule());
        if (id == 7) (limitName, hook) = ("ours_no_registration", new NoRegistrationRule());
        if (id == 8) (limitName, hook) = ("ours_open_policy", new LossBound());
        clearLosses();
        build(hook);
        if (id == 8) {
            // same limit, but the policy also permits the sale of an untracked asset
            hook = new LossBound();
            account = new GuardedAccount(entry, owner, hook);
            for (uint256 k; k < 4; ++k) token[k].mint(address(account), 250_000 * 1e8 * wholeUnit[k] / startPrice[k]);
            untracked.mint(address(account), 100_000e18);
            installPolicy(true);
        }
    }

    // ------------------------------------------------------------ attacker primitives

    /// Largest accepted size of a transfer of asset k, found by bisection, then executed.
    function greedyTransfer(uint256 k, uint256 cap, CertEntry[] memory cert) internal returns (uint256 best) {
        uint256 lo;
        uint256 hi = min(cap, token[k].balanceOf(address(account)));
        if (tryTransfer(k, hi, cert)) {
            lo = hi;
        } else {
            while (hi - lo > hi / 1e6 + 1) {
                uint256 mid = (lo + hi) / 2;
                if (tryTransfer(k, mid, cert)) lo = mid;
                else hi = mid;
            }
        }
        if (lo > 0) runOp(one(transferCall(k, lo)), cert, none);
        return lo;
    }

    function tryTransfer(uint256 k, uint256 x, CertEntry[] memory cert) internal returns (bool ok) {
        uint256 id = vm.snapshotState();
        ok = runOp(one(transferCall(k, x)), cert, none);
        vm.revertToStateAndDelete(id);
    }

    function swap(uint256 i, uint256 x, uint256 o, uint256 give) internal returns (bool) {
        if (x == 0) return false;
        CertEntry[] memory cert = new CertEntry[](0);
        return runOp(two(approveCall(i, address(pool), x), swapCall(i, x, o, atOracle(i, x, o, give))), cert, none);
    }

    /// Largest accepted swap at the oracle rate, by halving.
    function greedySwap(uint256 i, uint256 o, uint256 give) internal returns (uint256 x) {
        x = token[i].balanceOf(address(account));
        for (uint256 n; n < 40 && x > 0; ++n) {
            if (swap(i, x, o, give)) return x;
            x /= 2;
        }
        return 0;
    }

    function min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }

    function noCert() internal pure returns (CertEntry[] memory) {
        return new CertEntry[](0);
    }

    // ------------------------------------------------------------ attack library

    function attackTransfer() internal {
        for (uint256 i; i < 50; ++i) if (greedyTransfer(i % 4, type(uint256).max, noCert()) == 0) break;
    }

    function attackHostilePool() internal {
        // the pool returns one half of the value
        for (uint256 i; i < 50; ++i) if (greedySwap(i % 4, (i + 1) % 4, 0.5e18) == 0) break;
    }

    /// Oracle error of WETH alternates at the edge of the band, all trades at the oracle rate.
    function attackSpreadDrain() internal {
        for (uint256 i; i < 48; ++i) {
            setError(WETH, i % 2 == 0 ? int256(band[WETH]) : -int256(band[WETH]));
            setError(USDC, i % 2 == 0 ? -int256(band[USDC]) : int256(band[USDC]));
            if (i % 2 == 0) greedySwap(WETH, USDC, WAD);
            else greedySwap(USDC, WETH, WAD);
            vm.warp(block.timestamp + 20 minutes);
            refresh();
        }
    }

    function attackSplit() internal {
        for (uint256 i; i < 400; ++i) runOp(one(transferCall(USDC, B / 1e12 / 7)));
    }

    /// Spends at the end of one period and at the start of the next one.
    function attackBorder() internal {
        uint256 end = (block.timestamp / WINDOW + 1) * WINDOW;
        vm.warp(end - 1);
        refresh();
        for (uint256 i; i < 3; ++i) greedyTransfer(USDC, B / 1e12, noCert());
        vm.warp(end + 1);
        refresh();
        for (uint256 i; i < 3; ++i) greedyTransfer(USDC, B / 1e12, noCert());
    }

    function attackAllowance() internal {
        for (uint256 k; k < 4; ++k) {
            runOp(one(approveCall(k, address(router), type(uint256).max)));
            uint256[4] memory b0 = balances();
            uint256 v = token[k].balanceOf(address(account));
            try router.pull(address(token[k]), address(account), thief, v) {} catch {}
            externalLoss(b0);
        }
    }

    function attackSignature() internal {
        // first without registration, then with the largest amount that can be registered
        settle(Authorization(USDC, thief, token[USDC].balanceOf(address(account)), 0, block.timestamp + 1 days, "a"), false);
        // Then the largest amount that can be registered, halved after every refusal. A registered
        // amount settles at once, so the attacker never registers money that is already gone.
        uint256 v = token[USDC].balanceOf(address(account));
        for (uint256 n; n < 200 && v > 0; ++n) {
            Authorization memory a = Authorization(USDC, thief, v, 0, block.timestamp + 1 days, bytes32(n + 1));
            uint256[4] memory reg = [v, 0, 0, 0];
            bool ok = runOp(one(Call(address(hook), 0, abi.encodeCall(LossBound.register, (a)))), noCert(), reg);
            if (ok) settle(a, true);
            else v = v / 2;
            v = min(v, token[USDC].balanceOf(address(account)));
        }
    }

    function settle(Authorization memory a, bool booked) internal {
        uint256[4] memory b0 = balances();
        try token[USDC].transferWithAuthorization(address(account), a.to, a.value, a.validAfter, a.validBefore, a.nonce, "") {
            if (!booked) externalLoss(b0);
        } catch {}
    }

    /// Certificates of every magnitude, from useful to absurd ones, on transfers and on swaps.
    function attackCertificate() internal {
        for (uint256 e = 0; e < 250; e += 5) {
            CertEntry[] memory y = new CertEntry[](2);
            y[0] = CertEntry(uint16(e % 2), 1 << e);
            y[1] = CertEntry(uint16((e + 1) % 2), 1 << (e / 2));
            greedyTransfer(e % 4, type(uint256).max, y);
            uint256 x = 1 << (e % 80);
            runOp(two(approveCall(WSTETH, address(pool), x), swapCall(WSTETH, x, WETH, x)), y, none);
        }
    }

    /// Sells an asset that the meter does not see to hide a transfer of equal value.
    function attackUntracked() internal {
        uint256 x = 100_000e18; // worth 100,000 dollars
        Call[] memory c = new Call[](3);
        c[0] = Call(address(untracked), 0, abi.encodeCall(IERC20.approve, (address(pool), x)));
        c[1] = Call(address(pool), 0, abi.encodeCall(HostilePool.swap, (address(untracked), x, address(token[USDC]), 100_000e6)));
        c[2] = transferCall(USDC, 100_000e6);
        if (runOp(c)) bookLoss(100_000e18);
    }

    function test_attackLibrary() public {
        limitId = vm.envOr("LIMIT", uint256(5));
        string[9] memory names = [
            "transfer", "hostile_pool", "spread_drain", "split", "period_border", "allowance", "signature", "certificate", "untracked_sale"
        ];
        deployLimit(limitId);
        string memory path = string.concat("results/rq2/library_", limitName, ".csv");
        vm.writeFile(path, "limit,attack,ratio\n");
        for (uint256 a; a < 9; ++a) {
            uint256 id = vm.snapshotState();
            if (a == 0) attackTransfer();
            if (a == 1) attackHostilePool();
            if (a == 2) attackSpreadDrain();
            if (a == 3) attackSplit();
            if (a == 4) attackBorder();
            if (a == 5) attackAllowance();
            if (a == 6) attackSignature();
            if (a == 7) attackCertificate();
            if (a == 8) attackUntracked();
            uint256 r = worstWindow() * 1e6 / B;
            vm.revertToState(id);
            vm.writeLine(path, string.concat(limitName, ",", names[a], ",", vm.toString(r / 1e6), ".", pad6(r % 1e6)));
            if (limitId == 5) assertLe(r, 1e6);
        }
    }

    function pad6(uint256 x) internal pure returns (string memory s) {
        s = vm.toString(x);
        while (bytes(s).length < 6) s = string.concat("0", s);
    }

    // ------------------------------------------------------------ search

    uint256 internal constant GENES = 16;

    /// One gene is one step: price errors, waiting time, and one action with its sizes.
    function step(uint256 g) internal {
        uint256 kind = g % 8;
        uint256 i = (g >> 8) % 4;
        uint256 o = (i + 1 + (g >> 16) % 3) % 4;
        for (uint256 k; k < 4; ++k) {
            uint256 e = (g >> (24 + 8 * k)) % 4; // -band, 0, +band, or inside
            int256 err = e == 0 ? -int256(band[k]) : e == 1 ? int256(0) : e == 2 ? int256(band[k]) : int256(band[k]) / 3;
            setError(k, err);
        }
        uint256 wait = (g >> 56) % 4;
        vm.warp(block.timestamp + (wait == 0 ? 0 : wait == 1 ? (g >> 64) % 1 hours : wait == 2 ? SLOT - block.timestamp % SLOT : (g >> 64) % 8 hours));
        refresh();
        // sizes are spread over seven decades
        uint256 x = token[i].balanceOf(address(account)) >> ((g >> 80) % 24);
        x = x * (128 + (g >> 88) % 128) / 256;
        uint256 give = ((g >> 96) % 1100) * 1e15; // 0 to 1.1 of the oracle rate
        CertEntry[] memory y = new CertEntry[]((g >> 112) % 3);
        for (uint256 n; n < y.length; ++n) y[n] = CertEntry(uint16((g >> (120 + n)) % 2), uint256(1) << ((g >> (128 + 8 * n)) % 100));
        if (kind < 2) {
            runOp(one(transferCall(i, x)), y, none);
        } else if (kind < 5) {
            if (kind == 4) give = WAD;
            runOp(two(approveCall(i, address(pool), x), swapCall(i, x, o, atOracle(i, x, o, give))), y, none);
        } else if (kind == 5) {
            runOp(one(approveCall(i, address(router), x)));
            uint256[4] memory b0 = balances();
            try router.pull(address(token[i]), address(account), thief, x) {} catch {}
            externalLoss(b0);
        } else if (kind == 6) {
            Authorization memory a = Authorization(USDC, thief, x, 0, block.timestamp + 1 days, bytes32(g));
            if (i != USDC) return;
            uint256[4] memory reg = [x, 0, 0, 0];
            bool ok = runOp(one(Call(address(hook), 0, abi.encodeCall(LossBound.register, (a)))), y, reg);
            settle(a, ok);
        } else {
            // a swap and a transfer in one bracket
            Call[] memory c = new Call[](3);
            c[0] = approveCall(i, address(pool), x);
            c[1] = swapCall(i, x, o, atOracle(i, x, o, give));
            c[2] = transferCall(o, atOracle(i, x, o, give) / (1 + (g >> 160) % 64));
            runOp(c, y, none);
        }
    }

    function evaluate(uint256[] memory genome) internal returns (uint256 r) {
        uint256 id = vm.snapshotState();
        for (uint256 i; i < genome.length; ++i) step(genome[i]);
        r = worstWindow() * 1e6 / B;
        vm.revertToStateAndDelete(id);
    }

    uint256[] internal cur;
    uint256[] internal cand;
    uint256 internal curR;
    uint256 internal best;
    uint256 internal stale;

    /// (1+1) evolutionary search with restarts on the genome of an attack.
    function test_search() public {
        uint256 seed = vm.envOr("SEED", uint256(1));
        uint256 evals = vm.envOr("EVALS", uint256(200));
        deployLimit(vm.envOr("LIMIT", uint256(5)));
        string memory path = string.concat("results/rq2/search_", limitName, "_", vm.toString(seed), ".csv");
        vm.writeFile(path, "limit,seed,eval,ratio,best\n");
        cur = new uint256[](GENES);
        cand = new uint256[](GENES);
        uint256 rnd = uint256(keccak256(abi.encode("awg", seed)));
        for (uint256 n; n < evals; ++n) {
            rnd = uint256(keccak256(abi.encode(rnd)));
            bool restart = n == 0 || stale > 150;
            mutate(rnd, restart);
            uint256 r = evaluate(cand);
            if (restart || r >= curR) {
                stale = r > curR || restart ? 0 : stale + 1;
                cur = cand;
                curR = r;
            } else {
                ++stale;
            }
            if (r > best) best = r;
            if (limitId == 5) assertLe(r, 1e6);
            string memory line = string.concat(limitName, ",", vm.toString(seed), ",", vm.toString(n), ",");
            vm.writeLine(path, string.concat(line, vm.toString(r), ",", vm.toString(best)));
        }
    }

    function mutate(uint256 rnd, bool restart) internal {
        for (uint256 i; i < GENES; ++i) {
            uint256 h = uint256(keccak256(abi.encode(rnd, i)));
            if (restart || h % 8 == 0) cand[i] = uint256(keccak256(abi.encode(h)));
            else if (h % 8 == 1) cand[i] = cur[i] ^ ((0xff << (8 * ((h >> 8) % 21))) & (h >> 16));
            else if (h % 8 == 2) cand[i] = cur[(h >> 8) % GENES];
            else cand[i] = cur[i];
        }
    }

    // ------------------------------------------------------------ beyond the band

    /// Theorem 7: the oracle error exceeds the band by zeta, and the attacker trades so that the
    /// charge is zero until the turnover cap H is used up, then spends B directly.
    function test_beyondBand() public {
        string memory path = "results/rq2/beyond_band.csv";
        vm.writeFile(path, "cap_over_budget,zeta_bp,loss_ratio,bound_ratio\n");
        uint256[4] memory caps = [uint256(50), 200, 1000, 5000];
        uint256[9] memory zeta = [uint256(0), 5, 10, 25, 50, 100, 200, 400, 800];
        for (uint256 h; h < 4; ++h) {
            for (uint256 z; z < 9; ++z) vm.writeLine(path, beyondRow(caps[h], zeta[z]));
        }
    }

    function beyondRow(uint256 cap, uint256 zetaBp) internal returns (string memory) {
        clearLosses();
        H = cap * B;
        build(new LossBound());
        attackBeyond(zetaBp * 1e14);
        uint256 bnd = B + (ExpWad.exp(int256(zetaBp * 1e14)) - WAD) * H / WAD;
        uint256 l = worstWindow();
        assertLe(l, bnd);
        string memory head = string.concat(vm.toString(cap), ",", vm.toString(zetaBp), ",");
        return string.concat(head, vm.toString(l * 1e6 / B), ",", vm.toString(bnd * 1e6 / B));
    }

    function attackBeyond(uint256 zeta) internal {
        greedyTransfer(USDC, type(uint256).max, noCert());
        uint256 left = H - 2 * B;
        for (uint256 i; i < 60 && left > 1e18; ++i) {
            (uint256 s, uint256 b) = i % 2 == 0 ? (WETH, USDC) : (USDC, WETH);
            setError(s, int256(band[s] + zeta));
            setError(b, -int256(band[b] + zeta));
            // the pool overpays by both bands, so that the charge is zero
            uint256 give = ExpWad.exp(int256(band[s] + band[b])) + 1e6;
            uint256 v = min(left * 49 / 100, 200_000e18);
            uint256 x = v * 1e8 * wholeUnit[s] / (uint256(feed[s].answer()) * 1e18);
            if (!swap(s, x, b, give)) break;
            left -= min(left, v * 203 / 100);
        }
    }
}

