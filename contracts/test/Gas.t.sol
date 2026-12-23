// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {World, ExpWad} from "./World.sol";
import {LossBound} from "../src/LossBound.sol";
import {GuardedAccount} from "../src/GuardedAccount.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "../src/Types.sol";
import "./mocks/Mocks.sol";

/// RQ3: execution gas of the hook as a function of n, |S|, m, and the number of certificate entries.
/// Every measurement runs in its own transaction (forge --isolate), so all storage starts cold.
contract GasTest is World {
    string internal constant PATH = "results/rq3/gas.csv";

    function configure(uint256 n, uint256 spenders, uint8 slots, uint256 ratios) internal {
        hook = new LossBound();
        account = new GuardedAccount(entry, owner, hook);
        Policy memory p;
        p.sessionKey = session;
        p.expiry = uint48(block.timestamp + 365 days);
        p.slotLength = uint32(WINDOW / slots);
        p.slots = slots;
        p.budget = 1e24;
        p.turnoverCap = 1e27;
        p.lifetimeBudget = 1e27;
        p.assets = new Asset[](n);
        for (uint256 k; k < n; ++k) {
            MockToken t = new MockToken("T", 18);
            MockFeed f = new MockFeed();
            f.set(1e8);
            t.mint(address(account), 1e24);
            p.assets[k] = Asset(address(t), address(f), 18, 8, 1 days, 1.01e18, 0.99e18);
        }
        p.ratios = new Ratio[](ratios);
        for (uint256 i; i < ratios; ++i) p.ratios[i] = Ratio(uint8(i % n), uint8((i + 1) % n), address(0), 0, 0, 1.001e18);
        p.spenders = new address[](spenders);
        for (uint256 i; i < spenders; ++i) p.spenders[i] = address(uint160(0x1000 + i));
        p.recipients = new address[](1);
        p.recipients[0] = thief;
        p.calls = new CallRule[](1);
        p.calls[0] = CallRule(p.assets[0].token, IERC20.transfer.selector, 3);
        vm.prank(address(account));
        hook.install(p);
        token[0] = MockToken(p.assets[0].token);
        feed[0] = MockFeed(p.assets[0].feed);
    }

    /// Gas of a session operation minus gas of the same operation without the hook, in a steady state.
    function measure(uint256 ratios) internal returns (uint256) {
        Call[] memory c = one(transferCall(0, 1e18));
        CertEntry[] memory y = new CertEntry[](ratios);
        for (uint256 i; i < ratios; ++i) y[i] = CertEntry(uint16(i), 1e10);
        vm.startPrank(entry);
        account.executeSession(c, y); // the slot is in use from here on
        account.execute(c);
        account.executeSession(c, y);
        uint256 with_ = lastGas();
        account.execute(c);
        uint256 without = lastGas();
        vm.stopPrank();
        return with_ - without;
    }

    /// Second word of the answer of `lastCallGas`, read without the struct decoder.
    function lastGas() internal returns (uint256 used) {
        (, bytes memory r) = address(vm).call(abi.encodeWithSignature("lastCallGas()"));
        assembly {
            used := mload(add(r, 64))
        }
    }

    function row(string memory what, uint256 n, uint256 s, uint8 m, uint256 y) internal {
        configure(n, s, m, y);
        string memory a = string.concat(what, ",", vm.toString(n), ",", vm.toString(s), ",", vm.toString(uint256(m)), ",");
        vm.writeLine(PATH, string.concat(a, vm.toString(y), ",", vm.toString(measure(y))));
    }

    function test_gas() public {
        build(new LossBound());
        vm.createDir("results/rq3", true);
        vm.writeFile(PATH, "sweep,assets,spenders,slots,entries,gas\n");
        for (uint256 n = 2; n <= 16; n += 2) row("assets", n, 1, 6, 0);
        for (uint256 s = 1; s <= 8; ++s) row("spenders", 4, s, 6, 0);
        uint8[7] memory ms = [1, 3, 6, 12, 24, 48, 96];
        for (uint256 i; i < 7; ++i) row("slots", 4, 1, ms[i], 0);
        for (uint256 y; y <= 7; ++y) row("entries", 4, 1, 6, y);
    }
}
