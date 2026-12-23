// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {PackedUserOperation} from "@account-abstraction/interfaces/PackedUserOperation.sol";
import {_packValidationData} from "@account-abstraction/core/Helpers.sol";
import "./Types.sol";

/// Validator and hook of a loss-bounded session. All state is keyed by the account that calls.
contract LossBound {
    using Math for uint256;

    uint256 internal constant WAD = 1e18;
    uint8 public constant ANY = 1; // no constraint on the first argument
    uint8 public constant SPENDER = 2; // first argument must be a permitted spender
    uint8 public constant RECIPIENT = 3; // first argument must be a permitted recipient

    bytes4 internal constant APPROVE = 0x095ea7b3;
    bytes4 internal constant INCREASE_ALLOWANCE = 0x39509351;
    bytes32 internal constant TRANSFER_WITH_AUTHORIZATION_TYPEHASH = keccak256(
        "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );

    struct Session {
        address key;
        uint48 expiry;
        uint32 slotLength;
        uint8 slots;
        uint96 budget;
        uint96 turnoverCap;
        uint96 lifetimeBudget;
        uint96 lifetimeSpent;
        uint256 gasLeft;
    }

    /// Ring position. `tag` is the slot number plus one, so that zero means unused.
    struct Slot {
        uint64 tag;
        uint96 charge;
        uint96 turnover;
    }

    mapping(address => Session) public sessions;
    mapping(address => Asset[]) internal _assets;
    mapping(address => Ratio[]) internal _ratios;
    mapping(address => address[]) internal _spenders;
    mapping(address => mapping(address => bool)) public isSpender;
    mapping(address => mapping(address => bool)) public isRecipient;
    mapping(address => mapping(bytes32 => uint8)) public callKind;
    mapping(address => mapping(uint256 => Slot)) public ring;
    mapping(address => mapping(bytes32 => bool)) public registered;
    mapping(address => bool) public tracksNative;

    event Charged(address indexed account, uint256 charge, uint256 turnover);
    event Registered(address indexed account, bytes32 digest, uint8 asset, uint256 value);

    error AlreadyInstalled();
    error BadPolicy(uint256 reason);
    error Locked();
    error NotLocked();
    error StalePrice(uint256 asset);
    error BadCertificate();
    error OpenAllowance(address token, address spender);
    error BudgetExceeded(uint256 used, uint256 budget);
    error TurnoverExceeded(uint256 used, uint256 cap);
    error LifetimeExceeded(uint256 used, uint256 budget);
    error BadAuthorization();

    // ---------------------------------------------------------------- installation

    /// Called by the account in an operation signed by the master key.
    function install(Policy calldata p) external {
        Session storage s = sessions[msg.sender];
        if (s.key != address(0)) revert AlreadyInstalled();
        if (p.sessionKey == address(0) || p.slots == 0 || p.slotLength == 0) revert BadPolicy(1);
        if (p.assets.length == 0 || p.assets.length > 32) revert BadPolicy(2);

        for (uint256 i; i < p.assets.length; ++i) {
            Asset calldata a = p.assets[i];
            if (a.up < WAD || a.lo > WAD || a.lo == 0) revert BadPolicy(3);
            for (uint256 j; j < i; ++j) if (p.assets[j].token == a.token) revert BadPolicy(4);
            if (a.token == address(0)) tracksNative[msg.sender] = true;
            _assets[msg.sender].push(a);
        }
        for (uint256 i; i < p.ratios.length; ++i) {
            Ratio calldata r = p.ratios[i];
            if (r.k >= p.assets.length || r.l >= p.assets.length || r.k == r.l || r.up < WAD) revert BadPolicy(5);
            _ratios[msg.sender].push(r);
        }
        for (uint256 i; i < p.spenders.length; ++i) {
            address sp = p.spenders[i];
            if (isSpender[msg.sender][sp]) revert BadPolicy(6);
            isSpender[msg.sender][sp] = true;
            _spenders[msg.sender].push(sp);
            // clean start
            for (uint256 k; k < p.assets.length; ++k) {
                address t = p.assets[k].token;
                if (t != address(0) && IERC20Min(t).allowance(msg.sender, sp) != 0) revert OpenAllowance(t, sp);
            }
        }
        for (uint256 i; i < p.recipients.length; ++i) isRecipient[msg.sender][p.recipients[i]] = true;
        for (uint256 i; i < p.calls.length; ++i) {
            CallRule calldata c = p.calls[i];
            if (c.target == msg.sender || c.target == address(this) || c.kind == 0 || c.kind > RECIPIENT) {
                revert BadPolicy(7);
            }
            // an approval must always name a permitted spender
            if ((c.selector == APPROVE || c.selector == INCREASE_ALLOWANCE) && c.kind != SPENDER) revert BadPolicy(8);
            callKind[msg.sender][_ruleKey(c.target, c.selector)] = c.kind;
        }
        s.key = p.sessionKey;
        s.expiry = p.expiry;
        s.slotLength = p.slotLength;
        s.slots = p.slots;
        s.budget = p.budget;
        s.turnoverCap = p.turnoverCap;
        s.lifetimeBudget = p.lifetimeBudget;
        s.gasLeft = p.gasAllowance;
    }

    /// Ends the session. The policy data stays, and a new session needs a fresh hook instance.
    function revoke() external {
        sessions[msg.sender].expiry = 1;
    }

    // ---------------------------------------------------------------- validation phase

    /// Uses neither the clock nor an oracle, as the mempool rules require.
    function validateSession(PackedUserOperation calldata op, bytes32 opHash, bytes calldata signature, Call[] calldata calls)
        external
        returns (uint256)
    {
        Session storage s = sessions[msg.sender];
        (address signer, ECDSA.RecoverError err,) =
            ECDSA.tryRecover(MessageHashUtils.toEthSignedMessageHash(opHash), signature);
        if (err != ECDSA.RecoverError.NoError || signer != s.key || s.key == address(0)) {
            return _packValidationData(true, s.expiry, 0);
        }
        for (uint256 i; i < calls.length; ++i) {
            if (!admissible(msg.sender, calls[i])) return _packValidationData(true, s.expiry, 0);
        }
        if (!_debitGas(s, op)) return _packValidationData(true, s.expiry, 0);
        return _packValidationData(false, s.expiry, 0);
    }

    function _debitGas(Session storage s, PackedUserOperation calldata op) internal virtual returns (bool) {
        if (op.paymasterAndData.length != 0) return true;
        uint256 gasLimit = uint256(uint128(bytes16(op.accountGasLimits))) + uint128(uint256(op.accountGasLimits))
            + op.preVerificationGas;
        uint256 worst = gasLimit * uint128(uint256(op.gasFees));
        if (worst > s.gasLeft) return false;
        s.gasLeft -= worst;
        return true;
    }

    function admissible(address account, Call calldata c) public view virtual returns (bool) {
        if (c.target == address(this)) return c.data.length >= 4 && bytes4(c.data) == this.register.selector;
        if (c.data.length > 0 && c.data.length < 4) return false;
        // the meter must see every asset that a call can spend
        if (c.value != 0 && !tracksNative[account]) return false;
        bytes4 sel = c.data.length == 0 ? bytes4(0) : bytes4(c.data);
        uint8 kind = callKind[account][_ruleKey(c.target, sel)];
        if (kind == ANY) return true;
        if (kind == 0 || c.data.length < 36) return false;
        uint256 word = uint256(bytes32(c.data[4:36]));
        if (word > type(uint160).max) return false;
        address arg = address(uint160(word));
        return kind == SPENDER ? isSpender[account][arg] : isRecipient[account][arg];
    }

    // ---------------------------------------------------------------- execution phase

    function preCheck() external {
        if (_t(msg.sender, 0) != 0) revert Locked();
        _tset(msg.sender, 0, 1);
        Asset[] storage a = _assets[msg.sender];
        for (uint256 k; k < a.length; ++k) {
            _tset(msg.sender, 1 + 2 * k, _balance(a[k].token, msg.sender));
            _tset(msg.sender, 2 + 2 * k, 0);
        }
    }

    /// Books a future transfer by signature in the current bracket.
    function register(Authorization calldata au) external virtual {
        if (_t(msg.sender, 0) != 1) revert NotLocked();
        if (au.asset >= _assets[msg.sender].length || !isRecipient[msg.sender][au.to]) revert BadAuthorization();
        if (au.validBefore > sessions[msg.sender].expiry) revert BadAuthorization();
        address token = _assets[msg.sender][au.asset].token;
        bytes32 h = authorizationDigest(token, msg.sender, au);
        if (registered[msg.sender][h]) revert BadAuthorization();
        registered[msg.sender][h] = true;
        uint256 key = 2 + 2 * uint256(au.asset);
        _tset(msg.sender, key, _t(msg.sender, key) + au.value);
        emit Registered(msg.sender, h, au.asset, au.value);
    }

    function postCheck(CertEntry[] calldata cert) external {
        if (_t(msg.sender, 0) != 1) revert NotLocked();
        int256[] memory d = bookedChange(msg.sender);
        _checkAllowances(msg.sender);
        (uint256 c, uint256 v) = _charge(msg.sender, d, cert);
        _record(msg.sender, c, v);
        _tset(msg.sender, 0, 0);
        emit Charged(msg.sender, c, v);
    }

    function bookedChange(address account) public view returns (int256[] memory d) {
        Asset[] storage a = _assets[account];
        d = new int256[](a.length);
        for (uint256 k; k < a.length; ++k) {
            uint256 before = _t(account, 1 + 2 * k) + _t(account, 2 + 2 * k);
            d[k] = int256(_balance(a[k].token, account)) - int256(before);
        }
    }

    function _checkAllowances(address account) internal view virtual {
        Asset[] storage a = _assets[account];
        address[] storage sp = _spenders[account];
        for (uint256 k; k < a.length; ++k) {
            address t = a[k].token;
            if (t == address(0)) continue;
            for (uint256 j; j < sp.length; ++j) {
                if (IERC20Min(t).allowance(account, sp[j]) != 0) revert OpenAllowance(t, sp[j]);
            }
        }
    }

    // ---------------------------------------------------------------- meter

    /// Charge and turnover of a booked change, in 1e-18 units of account, rounded against the session.
    /// The turnover also counts the value that the certificate nets out, so that the turnover cap limits
    /// the loss if a ratio constraint fails.
    function _charge(address account, int256[] memory d, CertEntry[] calldata cert)
        internal
        view
        virtual
        returns (uint256 charge, uint256 turnover)
    {
        for (uint256 i; i < cert.length; ++i) {
            if (cert[i].ratio >= _ratios[account].length || cert[i].amount > uint256(type(int256).max)) {
                revert BadCertificate();
            }
            Ratio storage r = _ratios[account][cert[i].ratio];
            uint256 shift = cert[i].amount.mulDiv(ratioCeil(account, r), WAD, Math.Rounding.Ceil);
            if (shift > uint256(type(int256).max)) revert BadCertificate();
            d[r.k] += int256(cert[i].amount);
            d[r.l] -= int256(shift);
            turnover += _high(account, r.l, shift);
        }
        uint256 outflow;
        uint256 inflow;
        for (uint256 k; k < d.length; ++k) {
            if (d[k] == 0) continue;
            if (d[k] < 0) {
                outflow += _high(account, k, uint256(-d[k]));
            } else {
                Asset storage a = _assets[account][k];
                uint256 p = _price(k, a.feed, a.maxAge);
                inflow += uint256(d[k]).mulDiv(p * a.lo, 10 ** (uint256(a.decimals) + a.feedDecimals));
                ++turnover; // covers the rounding of the inflow
            }
        }
        charge = outflow > inflow ? outflow - inflow : 0;
        turnover += outflow + inflow;
    }

    /// Value of x smallest units of asset k at the upper price, rounded up.
    function _high(address account, uint256 k, uint256 x) private view returns (uint256) {
        Asset storage a = _assets[account][k];
        uint256 p = _price(k, a.feed, a.maxAge);
        return x.mulDiv(p * a.up, 10 ** (uint256(a.decimals) + a.feedDecimals), Math.Rounding.Ceil);
    }

    /// Upper bound on the price of one smallest unit of k in smallest units of l, in WAD, rounded up.
    function ratioCeil(address account, Ratio storage r) internal view returns (uint256) {
        Asset storage ak = _assets[account][r.k];
        Asset storage al = _assets[account][r.l];
        uint256 pk = _price(r.k, ak.feed, ak.maxAge);
        uint256 pl = _price(r.l, al.feed, al.maxAge);
        // price of a whole k in whole l is num / den
        uint256 num;
        uint256 den;
        if (r.feed == address(0)) {
            num = pk * 10 ** al.feedDecimals;
            den = pl * 10 ** ak.feedDecimals;
        } else {
            num = _price(r.k, r.feed, r.maxAge);
            den = 10 ** r.feedDecimals;
            // the constraint must leave some price vector of the box: lo_k * p_k <= r * up_l * p_l
            uint256 left = (pk * ak.lo).mulDiv(den * 10 ** al.feedDecimals, 10 ** ak.feedDecimals);
            uint256 right = (num * r.up).mulDiv(pl * al.up, WAD, Math.Rounding.Ceil);
            if (left > right) revert BadCertificate();
        }
        return (num * r.up).mulDiv(10 ** al.decimals, den * 10 ** ak.decimals, Math.Rounding.Ceil);
    }

    function _price(uint256 k, address feed, uint32 maxAge) internal view returns (uint256) {
        (, int256 answer,, uint256 updatedAt,) = IFeed(feed).latestRoundData();
        if (answer <= 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > maxAge) revert StalePrice(k);
        return uint256(answer);
    }

    // ---------------------------------------------------------------- ledger

    function _record(address account, uint256 c, uint256 v) internal virtual {
        Session storage s = sessions[account];
        uint256 m = s.slots;
        uint256 j = block.timestamp / s.slotLength;
        uint256 pos = j % (m + 1);
        uint256 sumC = c;
        uint256 sumV = v;
        uint256 ownC = c;
        uint256 ownV = v;
        for (uint256 i; i <= m; ++i) {
            Slot storage q = ring[account][i];
            uint256 tag = q.tag;
            if (tag == 0 || tag - 1 + m < j) continue; // unused or older than slot j - m
            sumC += q.charge;
            sumV += q.turnover;
            if (i == pos) {
                ownC += q.charge;
                ownV += q.turnover;
            }
        }
        if (sumC > s.budget) revert BudgetExceeded(sumC, s.budget);
        if (sumV > s.turnoverCap) revert TurnoverExceeded(sumV, s.turnoverCap);
        uint256 life = uint256(s.lifetimeSpent) + c;
        if (life > s.lifetimeBudget) revert LifetimeExceeded(life, s.lifetimeBudget);
        // both sums are at most a uint96 at this point
        ring[account][pos] = Slot(uint64(j + 1), uint96(ownC), uint96(ownV));
        s.lifetimeSpent = uint96(life);
    }

    // ---------------------------------------------------------------- signature queries

    /// True if `digest` is a registered authorization of `account` and no bracket is open.
    function isAuthorized(address account, bytes32 digest) external view virtual returns (bool) {
        return registered[account][digest] && _t(account, 0) == 0;
    }

    function authorizationDigest(address token, address from, Authorization calldata au) public view returns (bytes32) {
        bytes32 h = keccak256(
            abi.encode(
                TRANSFER_WITH_AUTHORIZATION_TYPEHASH, from, au.to, au.value, au.validAfter, au.validBefore, au.nonce
            )
        );
        return MessageHashUtils.toTypedDataHash(IDomain(token).DOMAIN_SEPARATOR(), h);
    }

    // ---------------------------------------------------------------- helpers

    function assets(address account) external view returns (Asset[] memory) {
        return _assets[account];
    }

    function _ruleKey(address target, bytes4 sel) internal pure returns (bytes32) {
        return bytes32(uint256(uint160(target)) << 32 | uint32(sel));
    }

    function _balance(address token, address who) internal view returns (uint256) {
        return token == address(0) ? who.balance : IERC20Min(token).balanceOf(who);
    }

    function _tkey(address account, uint256 i) private pure returns (bytes32 k) {
        k = keccak256(abi.encode(account, i));
    }

    function _t(address account, uint256 i) internal view returns (uint256 v) {
        bytes32 k = _tkey(account, i);
        assembly ("memory-safe") {
            v := tload(k)
        }
    }

    function _tset(address account, uint256 i, uint256 v) internal {
        bytes32 k = _tkey(account, i);
        assembly ("memory-safe") {
            tstore(k, v)
        }
    }
}
