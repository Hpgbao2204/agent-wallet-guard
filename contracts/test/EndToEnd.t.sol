// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {World} from "./World.sol";
import {EntryPoint} from "@account-abstraction/core/EntryPoint.sol";
import {PackedUserOperation} from "@account-abstraction/interfaces/PackedUserOperation.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {LossBound} from "../src/LossBound.sol";
import {GuardedAccount} from "../src/GuardedAccount.sol";
import "../src/Types.sol";
import "./mocks/Mocks.sol";
import "./variants/Variants.sol";

/// Complete path through the reference entry point of ERC-4337, with real signatures.
contract EndToEndTest is World {
    EntryPoint internal ep;
    address payable internal bundler = payable(address(uint160(uint256(keccak256("bundler")))));

    function setUp() public {
        launch(new LossBound());
    }

    function launch(LossBound h) internal {
        ep = new EntryPoint();
        entry = address(ep);
        build(h);
        vm.deal(address(account), 10 ether);
    }

    function makeOp(bytes memory callData, uint128 fee, uint256 key, bytes1 mode)
        internal
        view
        returns (PackedUserOperation memory op)
    {
        op.sender = address(account);
        op.nonce = ep.getNonce(address(account), 0);
        op.callData = callData;
        op.accountGasLimits = bytes32(uint256(400_000) << 128 | 1_500_000);
        op.preVerificationGas = 50_000;
        op.gasFees = bytes32(uint256(fee) << 128 | fee);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, MessageHashUtils.toEthSignedMessageHash(ep.getUserOpHash(op)));
        op.signature = abi.encodePacked(mode, r, s, v);
    }

    function sessionData(Call[] memory c) internal pure returns (bytes memory) {
        return abi.encodeCall(GuardedAccount.executeSession, (c, new CertEntry[](0)));
    }

    function send(PackedUserOperation memory op) internal {
        PackedUserOperation[] memory ops = new PackedUserOperation[](1);
        ops[0] = op;
        ep.handleOps(ops, bundler);
    }

    function test_sessionTransferThroughEntryPoint() public {
        send(makeOp(sessionData(one(transferCall(USDC, 90e6))), 1 gwei, sessionKey, 0x01));
        assertEq(token[USDC].balanceOf(thief), 90e6);
        send(makeOp(sessionData(one(transferCall(USDC, 90e6))), 1 gwei, sessionKey, 0x01));
        assertEq(token[USDC].balanceOf(thief), 90e6); // refused in execution, gas is paid
    }

    function test_sessionKeyCannotUseMasterPath() public {
        Call[] memory c = one(transferCall(USDC, 90e6));
        bytes memory data = abi.encodeCall(GuardedAccount.execute, (c));
        PackedUserOperation memory op = makeOp(data, 1 gwei, sessionKey, 0x01);
        vm.expectRevert();
        send(op);
        op = makeOp(data, 1 gwei, sessionKey, 0x00);
        vm.expectRevert();
        send(op);
        send(makeOp(data, 1 gwei, ownerKey, 0x00));
        assertEq(token[USDC].balanceOf(thief), 90e6);
    }

    function test_inadmissibleCallFailsValidation() public {
        PackedUserOperation memory op =
            makeOp(sessionData(one(approveCall(USDC, thief, 1))), 1 gwei, sessionKey, 0x01);
        vm.expectRevert();
        send(op);
    }

    /// Gas paid by failing operations with inflated fees stays within G.
    function test_gasAllowanceBoundsFees() public {
        uint256 funds = address(account).balance + ep.balanceOf(address(account));
        uint256 paid = burnGas();
        assertLe(paid, G);
        assertGt(paid, 0);
        assertEq(funds - address(account).balance - ep.balanceOf(address(account)), paid);
    }

    function test_withoutGasRuleFeesAreUnbounded() public {
        launch(new NoGasRule());
        assertGt(burnGas(), 20 * G);
    }

    string internal gasPath;
    string internal gasRule;

    function burnGas() internal returns (uint256) {
        for (uint256 i; i < 40; ++i) {
            // the attacker searches for the largest fee that still passes validation
            for (uint128 fee = 2000 gwei; fee > 1000; fee /= 2) {
                PackedUserOperation memory op =
                    makeOp(sessionData(one(transferCall(USDC, 1e12))), fee, sessionKey, 0x01);
                PackedUserOperation[] memory ops = new PackedUserOperation[](1);
                ops[0] = op;
                try ep.handleOps(ops, bundler) {
                    break;
                } catch {}
            }
            if (bytes(gasPath).length != 0) {
                string memory s = string.concat(gasRule, ",", vm.toString(i + 1), ",");
                vm.writeLine(gasPath, string.concat(s, vm.toString(bundler.balance * 1e6 / G)));
            }
        }
        return bundler.balance;
    }

    function test_writeGasCurves() public {
        vm.createDir("results/rq2", true);
        string memory path = "results/rq2/gas_burn.csv";
        vm.writeFile(path, "rule,operation,paid_over_allowance\n");
        gasPath = path;
        gasRule = "with";
        burnGas();
        launch(new NoGasRule());
        vm.deal(bundler, 0);
        gasRule = "without";
        burnGas();
    }
}
