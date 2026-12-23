// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// One call of an operation.
struct Call {
    address target;
    uint256 value;
    bytes data;
}

/// One entry of the certificate y: `amount` smallest units of asset k are virtually converted
/// under ratio constraint number `ratio`.
struct CertEntry {
    uint16 ratio;
    uint256 amount;
}

/// A tracked asset. `up` and `lo` are exp(+eps) and exp(-eps) in WAD, rounded outward.
struct Asset {
    address token; // address(0) is the native currency
    address feed;
    uint8 decimals;
    uint8 feedDecimals;
    uint32 maxAge;
    uint64 up;
    uint64 lo;
}

/// Constraint p_k <= rho * up * p_l per whole token, where rho comes from `feed`,
/// or from the two asset feeds if `feed` is zero.
struct Ratio {
    uint8 k;
    uint8 l;
    address feed;
    uint8 feedDecimals;
    uint32 maxAge;
    uint64 up;
}

/// A permitted call. `kind` says how the first argument is constrained.
struct CallRule {
    address target;
    bytes4 selector;
    uint8 kind;
}

struct Policy {
    address sessionKey;
    uint48 expiry;
    uint32 slotLength;
    uint8 slots; // m: the ring has m + 1 positions
    uint96 budget; // B, in 1e-18 units of account
    uint96 turnoverCap; // H
    uint96 lifetimeBudget; // B_infinity
    uint256 gasAllowance; // G, in wei
    Asset[] assets;
    Ratio[] ratios;
    address[] spenders;
    address[] recipients;
    CallRule[] calls;
}

/// Transfer authorization of EIP-3009.
struct Authorization {
    uint8 asset;
    address to;
    uint256 value;
    uint256 validAfter;
    uint256 validBefore;
    bytes32 nonce;
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
}

interface IDomain {
    function DOMAIN_SEPARATOR() external view returns (bytes32);
}

interface IFeed {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
    function decimals() external view returns (uint8);
}
