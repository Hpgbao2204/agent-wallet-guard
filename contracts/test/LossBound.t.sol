// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {World, ExpWad} from "./World.sol";
import {LossBound} from "../src/LossBound.sol";
import {GuardedAccount} from "../src/GuardedAccount.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "../src/Types.sol";
import "./mocks/Mocks.sol";
import "./variants/Variants.sol";

contract LossBoundTest is World {
    uint256[4] internal none;
    CertEntry[] internal noCert;

    function setUp() public {
        build(new MeterHarness());
    }

    function test_transferWithinAndAboveBudget() public {
        assertTrue(runOp(one(transferCall(USDC, 99e6))));
        assertFalse(runOp(one(transferCall(USDC, 1e6))));
        assertEq(worstWindow(), 99e18);
    }

    function test_windowReleasesBudgetOnlyAfterT() public {
        vm.warp(block.timestamp + SLOT - 1); // end of a slot
        assertTrue(runOp(one(transferCall(USDC, 99e6))));
        vm.warp(block.timestamp + WINDOW);
        refresh();
        assertFalse(runOp(one(transferCall(USDC, 99e6))));
        vm.warp(block.timestamp + 1);
        refresh();
        assertTrue(runOp(one(transferCall(USDC, 99e6))));
        assertLe(worstWindow(), B);
    }

    function test_fairSwapIsChargedOnlyTheSpread() public {
        uint256 x = 1 ether;
        assertTrue(runOp(two(approveCall(WETH, address(pool), x), swapCall(WETH, x, USDC, 2500e6))));
        (uint64 tag, uint96 c,) = hook.ring(address(account), (block.timestamp / SLOT) % (SLOTS + 1));
        assertEq(tag, block.timestamp / SLOT + 1);
        // 2500 (e^0.01 - e^-0.005)
        assertApproxEqAbs(c, 37.594e18, 0.001e18);
    }

    function test_openAllowanceReverts() public {
        assertFalse(runOp(one(approveCall(USDC, address(router), 1))));
    }

    function test_approvalToStrangerIsNotAdmissible() public view {
        assertFalse(hook.admissible(address(account), approveCall(USDC, thief, 1)));
    }

    function test_accountHookAndUnknownTargetsAreNotAdmissible() public view {
        assertFalse(hook.admissible(address(account), Call(address(account), 0, abi.encodeWithSelector(GuardedAccount.execute.selector))));
        assertFalse(hook.admissible(address(account), Call(address(hook), 0, abi.encodeWithSelector(LossBound.revoke.selector))));
        assertFalse(hook.admissible(address(account), Call(address(untracked), 0, abi.encodeCall(IERC20.transfer, (thief, 1)))));
        assertFalse(hook.admissible(address(account), Call(thief, 1, "")));
    }

    function auth(uint256 v, bytes32 n) internal view returns (Authorization memory) {
        return Authorization(USDC, thief, v, 0, block.timestamp + 30 days, n);
    }

    function registerCall(Authorization memory a) internal view returns (Call memory) {
        return Call(address(hook), 0, abi.encodeCall(LossBound.register, (a)));
    }

    function settle(Authorization memory a) internal returns (bool ok) {
        (ok,) = address(token[a.asset]).call(
            abi.encodeCall(
                MockToken.transferWithAuthorization,
                (address(account), a.to, a.value, a.validAfter, a.validBefore, a.nonce, "")
            )
        );
    }

    function test_registeredPaymentSettlesOnceAndIsChargedAtRegistration() public {
        Authorization memory a = auth(60e6, "1");
        assertFalse(settle(a));
        uint256[4] memory reg = [uint256(60e6), 0, 0, 0];
        assertTrue(runOp(one(registerCall(a)), noCert, reg));
        assertFalse(runOp(one(transferCall(USDC, 60e6))));
        assertTrue(settle(a));
        assertFalse(settle(a));
        assertFalse(runOp(one(registerCall(a)), noCert, reg)); // same digest again
        assertEq(token[USDC].balanceOf(thief), 60e6);
    }

    function test_registerOutsideBracketReverts() public {
        vm.prank(address(account));
        vm.expectRevert(LossBound.NotLocked.selector);
        hook.register(auth(1, "1"));
    }

    function test_stalePriceStopsTheSession() public {
        vm.warp(block.timestamp + 1 days + 1);
        assertFalse(runOp(one(transferCall(USDC, 1e6))));
    }

    function test_certificateReducesChargeOfCorrelatedPair() public {
        // 2 wstETH for 2.4 WETH, a fair swap of 6000 dollars
        Call[] memory c = two(approveCall(WSTETH, address(pool), 2 ether), swapCall(WSTETH, 2 ether, WETH, 2.4 ether));
        assertFalse(runOp(c)); // 2 sinh(1%) of 6000 is 120
        CertEntry[] memory y = new CertEntry[](1);
        y[0] = CertEntry(0, 2 ether);
        assertTrue(runOp(c, y, none));
        (, uint96 ch,) = hook.ring(address(account), (block.timestamp / SLOT) % (SLOTS + 1));
        // Corollary 2: x (e^{eps_ab} - 1 + s) e^{eps_b}
        uint256 want = 6000 * (ExpWad.exp(0.001e18) - WAD) * ExpWad.exp(0.01e18) / WAD;
        assertApproxEqRel(ch, want, 1e12);
    }

    function test_nativeValueNeedsNativeInPolicy() public view {
        Call memory c = swapCall(WETH, 1, USDC, 1);
        assertTrue(hook.admissible(address(account), c));
        c.value = 1; // the policy does not track the native currency
        assertFalse(hook.admissible(address(account), c));
    }

    /// The turnover counts what a certificate nets out, so the cap also limits correlated pairs.
    function test_turnoverCountsNettedVolume() public {
        int256[] memory d = new int256[](4);
        d[WSTETH] = -2 ether;
        d[WETH] = 2.4 ether;
        CertEntry[] memory y = new CertEntry[](1);
        y[0] = CertEntry(0, 2 ether);
        (, uint256 v) = MeterHarness(address(hook)).charge(address(account), d, y);
        assertGe(v, 6000e18);
    }

    // ------------------------------------------------------------ properties

    /// Soundness of the meter: for every certificate and every price in the band, charge >= loss.
    function testFuzz_meterIsSound(int256[4] memory d, int256[4] memory err, uint256[2] memory y, uint256[2] memory useY)
        public
    {
        int256[] memory dd = new int256[](4);
        for (uint256 k; k < 4; ++k) {
            dd[k] = bound(d[k], -int256(1e7 * wholeUnit[k]), int256(1e7 * wholeUnit[k]));
        }
        // draw true prices around the reports, inside the box and the ratio constraints
        for (uint256 k; k < 3; ++k) {
            truePrice[k] = startPrice[k] * 1e10 * ExpWad.exp(bound(err[k], -int256(band[k]), int256(band[k]))) / WAD;
        }
        {
            uint256 cap = truePrice[USDT] * ExpWad.exp(0.001e18) / WAD;
            if (truePrice[USDC] > cap) truePrice[USDC] = cap;
            uint256 lo = 3000e18 * ExpWad.exp(-0.01e18) / WAD;
            uint256 hi = 3000e18 * ExpWad.exp(0.01e18) / WAD;
            uint256 cap2 = truePrice[WETH] * 12 / 10 * ExpWad.exp(0.001e18) / WAD;
            if (cap2 < hi) hi = cap2;
            vm.assume(lo <= hi);
            truePrice[WSTETH] = bound(uint256(err[3]), lo, hi);
        }
        uint256 n = (useY[0] & 1) + (useY[1] & 1);
        CertEntry[] memory cert = new CertEntry[](n);
        uint256 j;
        if (useY[0] & 1 == 1) cert[j++] = CertEntry(0, bound(y[0], 0, 1e26));
        if (useY[1] & 1 == 1) cert[j++] = CertEntry(1, bound(y[1], 0, 1e14));
        int256 loss;
        for (uint256 k; k < 4; ++k) loss -= dd[k] * int256(truePrice[k]) / int256(wholeUnit[k]);
        (uint256 c,) = MeterHarness(address(hook)).charge(address(account), dd, cert);
        assertGe(int256(c) + 8, loss); // 8 units of 1e-18 for the truncation of the accountant
    }

    /// The ring never lets any window of length T exceed B, and it agrees with a brute-force sum.
    function testFuzz_ringCoversEveryWindow(uint256 seed) public {
        uint256[] memory t = new uint256[](40);
        uint256[] memory c = new uint256[](40);
        uint256 n;
        for (uint256 i; i < 40; ++i) {
            seed = uint256(keccak256(abi.encode(seed)));
            vm.warp(block.timestamp + (seed % 3 == 0 ? seed % (2 * WINDOW) : seed % SLOT));
            uint256 x = (seed >> 128) % 60e18;
            uint256 slot = block.timestamp / SLOT;
            uint256 inRing;
            uint256 inWindow;
            for (uint256 k; k < n; ++k) {
                if (t[k] / SLOT + SLOTS >= slot) inRing += c[k];
                if (t[k] + WINDOW >= block.timestamp) inWindow += c[k];
            }
            (bool ok,) = address(hook).call(abi.encodeCall(MeterHarness.record, (address(account), x, 0)));
            assertEq(ok, inRing + x <= B);
            if (ok) {
                assertLe(inWindow + x, B);
                (t[n], c[n]) = (block.timestamp, x);
                ++n;
            }
        }
    }

    /// Theorem 7 with certificates: all bands fail by zeta, and loss <= charge + (e^{2 zeta} - 1) turnover.
    function testFuzz_lossBeyondTheBand(int256[4] memory d, uint256[2] memory y, uint256 z, uint256 corner) public {
        int256 zeta = int256(bound(z, 0, 0.2e18));
        int256[] memory dd = new int256[](4);
        for (uint256 k; k < 4; ++k) dd[k] = bound(d[k], -int256(1e7 * wholeUnit[k]), int256(1e7 * wholeUnit[k]));
        uint256[4] memory p;
        for (uint256 k; k < 4; ++k) {
            int256 e = int256(band[k]) + zeta;
            p[k] = startPrice[k] * 1e10 * ExpWad.exp((corner >> k) & 1 == 1 ? e : -e) / WAD;
        }
        // the ratio constraints may fail by zeta as well
        uint256 cap = p[USDT] * ExpWad.exp(0.001e18 + zeta) / WAD;
        if (p[USDC] > cap) p[USDC] = cap;
        cap = p[WETH] * 12 / 10 * ExpWad.exp(0.001e18 + zeta) / WAD;
        if (p[WSTETH] > cap) p[WSTETH] = cap;
        CertEntry[] memory cert = new CertEntry[](2);
        cert[0] = CertEntry(0, bound(y[0], 0, 1e26));
        cert[1] = CertEntry(1, bound(y[1], 0, 1e14));
        int256 loss;
        for (uint256 k; k < 4; ++k) loss -= dd[k] * int256(p[k]) / int256(wholeUnit[k]);
        (uint256 c, uint256 v) = MeterHarness(address(hook)).charge(address(account), dd, cert);
        uint256 rhs = c + v * (ExpWad.exp(2 * zeta) + 10 - WAD) / WAD + 1e12;
        assertGe(int256(rhs), loss);
    }

    /// Writes random inputs of the meter and its results for analysis/check_meter.py.
    function test_writeMeterCases() public {
        string memory path = "results/rq2/meter_cases.csv";
        vm.writeFile(path, "d0,d1,d2,d3,y0,y1,p0,p1,p2,p3,rho,charge,turnover\n");
        uint256 g = uint256(keccak256("meter"));
        for (uint256 i; i < 3000; ++i) {
            for (uint256 k; k < 4; ++k) {
                g = uint256(keccak256(abi.encode(g)));
                feed[k].set(startPrice[k] * (5000 + g % 10001) / 10000);
            }
            ratioFeed.set(uint256(feed[WSTETH].answer()) * 1e8 / uint256(feed[WETH].answer()));
            vm.writeLine(path, meterCase(g));
        }
    }

    function meterCase(uint256 g) internal view returns (string memory line) {
        int256[] memory d = new int256[](4);
        for (uint256 k; k < 4; ++k) {
            g = uint256(keccak256(abi.encode(g)));
            uint256 x = (g % (1e7 * wholeUnit[k])) >> ((g >> 128) % 60);
            d[k] = (g >> 255) == 1 ? int256(x) : -int256(x);
            line = string.concat(line, vm.toString(d[k]), ",");
        }
        CertEntry[] memory cert = new CertEntry[](2);
        cert[0] = CertEntry(0, (g >> 8) % 4 == 0 ? 0 : (g >> 16) % 1e25 >> ((g >> 200) % 60));
        cert[1] = CertEntry(1, (g >> 10) % 4 == 0 ? 0 : (g >> 32) % 1e13 >> ((g >> 210) % 40));
        line = string.concat(line, vm.toString(cert[0].amount), ",", vm.toString(cert[1].amount), ",");
        line = string.concat(line, meterReports());
        (uint256 c, uint256 v) = MeterHarness(address(hook)).charge(address(account), d, cert);
        return string.concat(line, vm.toString(c), ",", vm.toString(v));
    }

    function meterReports() internal view returns (string memory s) {
        for (uint256 k; k < 4; ++k) s = string.concat(s, vm.toString(uint256(feed[k].answer())), ",");
        s = string.concat(s, vm.toString(uint256(ratioFeed.answer())), ",");
    }
}
