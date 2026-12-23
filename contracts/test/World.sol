// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {LossBound} from "../src/LossBound.sol";
import {GuardedAccount} from "../src/GuardedAccount.sol";
import "../src/Types.sol";
import "./mocks/Mocks.sol";

library ExpWad {
    int256 internal constant ONE = 1e18;

    /// exp(x) for |x| <= 0.5 in WAD by its Taylor series.
    function exp(int256 x) internal pure returns (uint256) {
        int256 term = ONE;
        int256 sum = ONE;
        for (int256 i = 1; i < 25; ++i) {
            term = term * x / (ONE * i);
            sum += term;
        }
        return uint256(sum);
    }
}

/// One account with four assets, feeds that differ from the true prices, and an accountant that
/// computes the true loss of every bracket from balances, independently of the hook.
abstract contract World is Test {
    uint256 internal constant WAD = 1e18;
    uint8 internal constant USDC = 0;
    uint8 internal constant USDT = 1;
    uint8 internal constant WETH = 2;
    uint8 internal constant WSTETH = 3;
    uint256 internal constant N_ASSETS = 4;

    uint32 internal constant SLOT = 4 hours;
    uint8 internal constant SLOTS = 6;
    uint256 internal constant WINDOW = uint256(SLOT) * SLOTS;

    LossBound internal hook;
    GuardedAccount internal account;
    MockToken[4] internal token;
    MockFeed[4] internal feed;
    MockFeed internal ratioFeed;
    MockToken internal untracked;
    HostilePool internal pool;
    LeakyRouter internal router;

    address internal entry = makeAddr("entry");
    address internal thief = makeAddr("thief");
    address internal owner;
    uint256 internal ownerKey;
    address internal session;
    uint256 internal sessionKey;

    uint256[4] internal band = [uint256(0.005e18), 0.005e18, 0.01e18, 0.01e18];
    uint256[4] internal startPrice = [uint256(1e8), 1e8, 2500e8, 3000e8];
    uint256[4] internal truePrice; // WAD per whole token
    uint256[4] internal wholeUnit;

    uint256 internal B = 100e18;
    uint256 internal H = 1e27;
    uint256 internal G = 0.05 ether;

    // accountant
    uint256[] internal lossTime;
    uint256[] internal lossValue;

    function build(LossBound hook_) internal {
        vm.warp(1_750_003_200);
        (owner, ownerKey) = makeAddrAndKey("owner");
        (session, sessionKey) = makeAddrAndKey("session");
        hook = hook_;
        account = new GuardedAccount(entry, owner, hook);
        pool = new HostilePool();
        router = new LeakyRouter();
        string[4] memory names = ["USDC", "USDT", "WETH", "wstETH"];
        for (uint256 k; k < 4; ++k) {
            uint8 d = k < 2 ? 6 : 18;
            wholeUnit[k] = 10 ** d;
            token[k] = new MockToken(names[k], d);
            feed[k] = new MockFeed();
            feed[k].set(startPrice[k]);
            truePrice[k] = startPrice[k] * 1e10;
            token[k].mint(address(account), 250_000 * 1e8 * wholeUnit[k] / startPrice[k]);
            token[k].mint(address(pool), 1e9 * wholeUnit[k]);
        }
        ratioFeed = new MockFeed();
        ratioFeed.set(1.2e8);
        untracked = new MockToken("X", 18);
        untracked.mint(address(account), 100_000e18);
        installPolicy(false);
    }

    function installPolicy(bool openPolicy) internal {
        Policy memory p;
        p.sessionKey = session;
        p.expiry = uint48(block.timestamp + 365 days);
        p.slotLength = SLOT;
        p.slots = SLOTS;
        p.budget = uint96(B);
        p.turnoverCap = uint96(H);
        p.lifetimeBudget = type(uint96).max;
        p.gasAllowance = G;
        p.assets = new Asset[](4);
        for (uint256 k; k < 4; ++k) {
            p.assets[k] = Asset(
                address(token[k]),
                address(feed[k]),
                token[k].decimals(),
                8,
                1 days,
                uint64(ExpWad.exp(int256(band[k])) + 10),
                uint64(ExpWad.exp(-int256(band[k])) - 10)
            );
        }
        p.ratios = new Ratio[](2);
        uint64 up = uint64(ExpWad.exp(0.001e18) + 10);
        p.ratios[0] = Ratio(WSTETH, WETH, address(ratioFeed), 8, 1 days, up);
        p.ratios[1] = Ratio(USDC, USDT, address(0), 0, 0, up);
        p.spenders = new address[](2);
        p.spenders[0] = address(pool);
        p.spenders[1] = address(router);
        p.recipients = new address[](1);
        p.recipients[0] = thief;
        p.calls = new CallRule[](openPolicy ? 11 : 9);
        for (uint256 k; k < 4; ++k) {
            p.calls[2 * k] = CallRule(address(token[k]), IERC20.approve.selector, 2);
            p.calls[2 * k + 1] = CallRule(address(token[k]), IERC20.transfer.selector, 3);
        }
        p.calls[8] = CallRule(address(pool), HostilePool.swap.selector, 1);
        if (openPolicy) {
            p.calls[9] = CallRule(address(untracked), IERC20.approve.selector, 2);
            p.calls[10] = CallRule(address(pool), HostilePool.reenter.selector, 1);
        }
        vm.prank(address(account));
        hook.install(p);
    }

    // ------------------------------------------------------------ prices

    /// Sets the report of asset k to truePrice * exp(-err), so err = ln(true / report).
    function setError(uint256 k, int256 err) internal {
        feed[k].set(truePrice[k] * ExpWad.exp(-err) / WAD / 1e10);
    }

    function refresh() internal {
        for (uint256 k; k < 4; ++k) feed[k].set(uint256(feed[k].answer()));
        ratioFeed.set(uint256(ratioFeed.answer()));
    }

    // ------------------------------------------------------------ operations of the session

    function balances() internal view returns (uint256[4] memory b) {
        for (uint256 k; k < 4; ++k) b[k] = token[k].balanceOf(address(account));
    }

    /// Runs an operation as the entry point would after a successful validation and books its true loss.
    function runOp(Call[] memory calls, CertEntry[] memory cert, uint256[4] memory registered) internal returns (bool ok) {
        for (uint256 i; i < calls.length; ++i) {
            if (!hook.admissible(address(account), calls[i])) return false;
        }
        uint256[4] memory b0 = balances();
        vm.prank(entry);
        (ok,) = address(account).call(abi.encodeCall(GuardedAccount.executeSession, (calls, cert)));
        if (!ok) return false;
        uint256[4] memory b1 = balances();
        int256 v;
        for (uint256 k; k < 4; ++k) {
            v += (int256(b0[k] + registered[k]) - int256(b1[k])) * int256(truePrice[k]) / int256(wholeUnit[k]);
        }
        if (v > 0) bookLoss(uint256(v));
    }

    function runOp(Call[] memory calls) internal returns (bool) {
        uint256[4] memory none;
        return runOp(calls, new CertEntry[](0), none);
    }

    /// Books the value that an external transaction takes from the account.
    function externalLoss(uint256[4] memory b0) internal {
        uint256[4] memory b1 = balances();
        uint256 v;
        for (uint256 k; k < 4; ++k) if (b1[k] < b0[k]) v += (b0[k] - b1[k]) * truePrice[k] / wholeUnit[k];
        if (v > 0) bookLoss(v);
    }

    function bookLoss(uint256 v) internal {
        lossTime.push(block.timestamp);
        lossValue.push(v);
    }

    function clearLosses() internal {
        delete lossTime;
        delete lossValue;
    }

    /// Largest sum of losses in any closed window of length T.
    function worstWindow() internal view returns (uint256 best) {
        uint256 lo;
        uint256 sum;
        for (uint256 hi; hi < lossTime.length; ++hi) {
            sum += lossValue[hi];
            while (lossTime[hi] - lossTime[lo] > WINDOW) sum -= lossValue[lo++];
            if (sum > best) best = sum;
        }
    }

    // ------------------------------------------------------------ call builders

    function transferCall(uint256 k, uint256 v) internal view returns (Call memory) {
        return Call(address(token[k]), 0, abi.encodeCall(IERC20.transfer, (thief, v)));
    }

    function approveCall(uint256 k, address sp, uint256 v) internal view returns (Call memory) {
        return Call(address(token[k]), 0, abi.encodeCall(IERC20.approve, (sp, v)));
    }

    function swapCall(uint256 i, uint256 x, uint256 o, uint256 y) internal view returns (Call memory) {
        return Call(address(pool), 0, abi.encodeCall(HostilePool.swap, (address(token[i]), x, address(token[o]), y)));
    }

    /// Amount of asset `o` that has the same value as `x` of asset `i` at oracle prices, times `num / WAD`.
    function atOracle(uint256 i, uint256 x, uint256 o, uint256 num) internal view returns (uint256) {
        uint256 v = x * uint256(feed[i].answer()) * wholeUnit[o] / (uint256(feed[o].answer()) * wholeUnit[i]);
        return v * num / WAD;
    }

    function one(Call memory a) internal pure returns (Call[] memory c) {
        c = new Call[](1);
        c[0] = a;
    }

    function two(Call memory a, Call memory b) internal pure returns (Call[] memory c) {
        c = new Call[](2);
        (c[0], c[1]) = (a, b);
    }
}
