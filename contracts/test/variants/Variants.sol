// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {PackedUserOperation} from "@account-abstraction/interfaces/PackedUserOperation.sol";
import {LossBound} from "../../src/LossBound.sol";
import "../../src/Types.sol";

/// Baseline limits. They share the account, the call rules, and all channel rules with LossBound,
/// so that a difference in the results comes from the meter alone.
abstract contract SpotValues is LossBound {
    using Math for uint256;

    function _spot(address account, int256[] memory d) internal view returns (uint256 outflow, uint256 inflow) {
        for (uint256 k; k < d.length; ++k) {
            if (d[k] == 0) continue;
            Asset storage a = _assets[account][k];
            uint256 p = _price(k, a.feed, a.maxAge);
            uint256 unit = 10 ** (uint256(a.decimals) + a.feedDecimals);
            if (d[k] < 0) outflow += uint256(-d[k]).mulDiv(p * WAD, unit, Math.Rounding.Ceil);
            else inflow += uint256(d[k]).mulDiv(p * WAD, unit);
        }
    }
}

/// No limit on value at all.
contract NoLimit is LossBound {
    function _charge(address, int256[] memory, CertEntry[] calldata) internal pure override returns (uint256, uint256) {
        return (0, 0);
    }
}

/// Cap per operation: gross outflow of one bracket is at most B, nothing is accumulated.
contract PerOperation is SpotValues {
    function _charge(address account, int256[] memory d, CertEntry[] calldata)
        internal
        view
        override
        returns (uint256 c, uint256 v)
    {
        (c, v) = _spot(account, d);
    }

    function _record(address account, uint256 c, uint256) internal view override {
        if (c > sessions[account].budget) revert BudgetExceeded(c, sessions[account].budget);
    }
}

/// Gross outflow at the upper price over the window.
contract GrossOutflow is LossBound {
    using Math for uint256;

    function _charge(address account, int256[] memory d, CertEntry[] calldata)
        internal
        view
        override
        returns (uint256 c, uint256)
    {
        for (uint256 k; k < d.length; ++k) {
            if (d[k] >= 0) continue;
            Asset storage a = _assets[account][k];
            uint256 p = _price(k, a.feed, a.maxAge);
            c += uint256(-d[k]).mulDiv(p * a.up, 10 ** (uint256(a.decimals) + a.feedDecimals), Math.Rounding.Ceil);
        }
        return (c, 0);
    }
}

/// Net value at the oracle price over the window.
contract SpotNet is SpotValues {
    function _charge(address account, int256[] memory d, CertEntry[] calldata)
        internal
        view
        override
        returns (uint256, uint256)
    {
        (uint256 o, uint256 i) = _spot(account, d);
        return (o > i ? o - i : 0, 0);
    }
}

/// Our meter, but the counter is reset at fixed period boundaries.
contract FixedPeriod is LossBound {
    mapping(address => uint256) public period;
    mapping(address => uint256) public used;

    function _record(address account, uint256 c, uint256) internal override {
        Session storage s = sessions[account];
        uint256 now_ = block.timestamp / (uint256(s.slotLength) * s.slots);
        if (period[account] != now_) (period[account], used[account]) = (now_, 0);
        used[account] += c;
        if (used[account] > s.budget) revert BudgetExceeded(used[account], s.budget);
    }
}

// -------------------------------------------------------------------- ablation: one rule removed

contract NoAllowanceRule is LossBound {
    function _checkAllowances(address) internal view override {}
}

/// Session signatures are accepted without registration, as a plain session-key validator would do.
contract NoRegistrationRule is LossBound {
    function isAuthorized(address, bytes32) external pure override returns (bool) {
        return true;
    }
}

contract NoGasRule is LossBound {
    function _debitGas(Session storage, PackedUserOperation calldata) internal pure override returns (bool) {
        return true;
    }
}

/// The turnover cap is not enforced.
contract NoTurnoverCap is LossBound {
    function _charge(address account, int256[] memory d, CertEntry[] calldata cert)
        internal
        view
        override
        returns (uint256 c, uint256)
    {
        (c,) = super._charge(account, d, cert);
        return (c, 0);
    }
}

/// Exposes the meter for differential tests.
contract MeterHarness is LossBound {
    function charge(address account, int256[] memory d, CertEntry[] calldata cert) external view returns (uint256, uint256) {
        return _charge(account, d, cert);
    }

    function record(address account, uint256 c, uint256 v) external {
        _record(account, c, v);
    }
}
