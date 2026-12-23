// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {IERC1271} from "@openzeppelin/contracts/interfaces/IERC1271.sol";

/// ERC-20 with EIP-3009 transfers that accept contract signatures, as USDC does.
contract MockToken is ERC20, EIP712 {
    bytes32 private constant TYPEHASH = keccak256(
        "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)"
    );
    uint8 private immutable _dec;
    mapping(address => mapping(bytes32 => bool)) public authorizationState;

    constructor(string memory s, uint8 d) ERC20(s, s) EIP712(s, "2") {
        _dec = d;
    }

    function decimals() public view override returns (uint8) {
        return _dec;
    }

    function mint(address to, uint256 v) external {
        _mint(to, v);
    }

    function DOMAIN_SEPARATOR() external view returns (bytes32) {
        return _domainSeparatorV4();
    }

    function transferWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256 validAfter,
        uint256 validBefore,
        bytes32 nonce,
        bytes calldata signature
    ) external {
        require(block.timestamp > validAfter && block.timestamp < validBefore, "time");
        require(!authorizationState[from][nonce], "used");
        bytes32 h = _hashTypedDataV4(keccak256(abi.encode(TYPEHASH, from, to, value, validAfter, validBefore, nonce)));
        require(IERC1271(from).isValidSignature(h, signature) == IERC1271.isValidSignature.selector, "signature");
        authorizationState[from][nonce] = true;
        _transfer(from, to, value);
    }
}

contract MockFeed {
    uint8 public constant decimals = 8;
    int256 public answer;
    uint256 public updatedAt;

    function set(uint256 a) external {
        answer = int256(a);
        updatedAt = block.timestamp;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }

    function latestAnswer() external view returns (int256) {
        return answer;
    }
}

/// Pool of the attacker. It gives whatever the caller asks for, as long as it holds the tokens.
contract HostilePool {
    function swap(address tokenIn, uint256 amountIn, address tokenOut, uint256 amountOut) external {
        if (amountIn != 0) ERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn);
        if (amountOut != 0) ERC20(tokenOut).transfer(msg.sender, amountOut);
    }

    /// Calls back into any contract, to test reentrancy.
    function reenter(address target, bytes calldata data) external returns (bool ok) {
        (ok,) = target.call(data);
    }
}

/// Honest but careless router: anybody may move the allowance of anybody through it.
contract LeakyRouter {
    function pull(address token, address from, address to, uint256 v) external {
        ERC20(token).transferFrom(from, to, v);
    }
}
