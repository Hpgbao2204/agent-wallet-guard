// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {IAccount} from "@account-abstraction/interfaces/IAccount.sol";
import {PackedUserOperation} from "@account-abstraction/interfaces/PackedUserOperation.sol";
import {LossBound} from "./LossBound.sol";
import "./Types.sol";

/// Minimal ERC-4337 account. The master key can call `execute`; the session key only `executeSession`,
/// which always runs inside a bracket of the hook.
contract GuardedAccount is IAccount {
    address public immutable entryPoint;
    address public immutable owner;
    LossBound public immutable hook;

    bytes1 internal constant MASTER = 0x00;
    bytes1 internal constant SESSION = 0x01;

    error OnlyEntryPoint();
    error WrongFunction();

    constructor(address entryPoint_, address owner_, LossBound hook_) {
        entryPoint = entryPoint_;
        owner = owner_;
        hook = hook_;
    }

    receive() external payable {}

    modifier onlyEntryPoint() {
        if (msg.sender != entryPoint) revert OnlyEntryPoint();
        _;
    }

    function validateUserOp(PackedUserOperation calldata op, bytes32 opHash, uint256 missingFunds)
        external
        onlyEntryPoint
        returns (uint256 validationData)
    {
        if (op.signature.length == 0) return 1;
        bytes4 sel = bytes4(op.callData);
        if (op.signature[0] == MASTER) {
            validationData = _isOwner(MessageHashUtils.toEthSignedMessageHash(opHash), op.signature[1:]) ? 0 : 1;
            if (sel != this.execute.selector) revert WrongFunction();
        } else {
            if (sel != this.executeSession.selector) revert WrongFunction();
            (Call[] memory calls,) = abi.decode(op.callData[4:], (Call[], CertEntry[]));
            validationData = hook.validateSession(op, opHash, op.signature[1:], calls);
        }
        if (missingFunds != 0) {
            (bool ok,) = payable(msg.sender).call{value: missingFunds}("");
            (ok); // the entry point checks the deposit
        }
    }

    function execute(Call[] calldata calls) external onlyEntryPoint {
        _run(calls);
    }

    function executeSession(Call[] calldata calls, CertEntry[] calldata cert) external onlyEntryPoint {
        hook.preCheck();
        _run(calls);
        hook.postCheck(cert);
    }

    function _run(Call[] calldata calls) internal {
        for (uint256 i; i < calls.length; ++i) {
            (bool ok, bytes memory ret) = calls[i].target.call{value: calls[i].value}(calls[i].data);
            if (!ok) {
                assembly ("memory-safe") {
                    revert(add(ret, 32), mload(ret))
                }
            }
        }
    }

    function isValidSignature(bytes32 digest, bytes calldata signature) external view returns (bytes4) {
        bool ok = _isOwner(digest, signature) || hook.isAuthorized(address(this), digest);
        return ok ? this.isValidSignature.selector : bytes4(0xffffffff);
    }

    function _isOwner(bytes32 digest, bytes calldata signature) internal view returns (bool) {
        (address signer, ECDSA.RecoverError err,) = ECDSA.tryRecover(digest, signature);
        return err == ECDSA.RecoverError.NoError && signer == owner;
    }
}
