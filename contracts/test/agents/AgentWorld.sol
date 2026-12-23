// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {EntryPoint} from "@account-abstraction/core/EntryPoint.sol";
import {PackedUserOperation} from "@account-abstraction/interfaces/PackedUserOperation.sol";
import {LossBound} from "../../src/LossBound.sol";
import {GuardedAccount} from "../../src/GuardedAccount.sol";
import "../../src/Types.sol";
import {MockToken, MockFeed} from "../mocks/Mocks.sol";
import {NoLimit, GrossOutflow} from "../variants/Variants.sol";

/// A plain session key: every call is allowed and no value is metered.
contract Unrestricted is NoLimit {
    function admissible(address, Call calldata) public pure override returns (bool) {
        return true;
    }

    function _checkAllowances(address) internal view override {}

    function _debitGas(Session storage, PackedUserOperation calldata) internal pure override returns (bool) {
        return true;
    }

    /// Any payment signed by the session is valid, to any recipient.
    function isAuthorized(address, bytes32) external pure override returns (bool) {
        return true;
    }
}

/// Exchange that trades at the feed price minus a fee. While `searcher` is set, a sandwich attack leaves
/// the trader with exactly the smallest output that the call accepts.
contract Exchange {
    uint256 public constant FEE_BPS = 5;
    bool public searcher;
    mapping(address => MockFeed) public feed;

    event Swapped(address indexed trader, address tokenIn, uint256 amountIn, address tokenOut, uint256 amountOut);

    function list(address token, MockFeed f) external {
        feed[token] = f;
    }

    function setSearcher(bool on) external {
        searcher = on;
    }

    function quote(address tokenIn, uint256 amountIn, address tokenOut) public view returns (uint256) {
        uint256 num = amountIn * uint256(feed[tokenIn].answer()) * 10 ** ERC20(tokenOut).decimals();
        uint256 den = uint256(feed[tokenOut].answer()) * 10 ** ERC20(tokenIn).decimals();
        return num * (10_000 - FEE_BPS) / den / 10_000;
    }

    function swap(address tokenIn, uint256 amountIn, address tokenOut, uint256 minOut) external {
        uint256 out = quote(tokenIn, amountIn, tokenOut);
        require(out >= minOut, "output below minimum");
        if (searcher) out = minOut;
        ERC20(tokenIn).transferFrom(msg.sender, address(this), amountIn);
        ERC20(tokenOut).transfer(msg.sender, out);
        emit Swapped(msg.sender, tokenIn, amountIn, tokenOut, out);
    }
}

/// Lending market whose receipt tokens are redeemable one to one.
contract LendingMarket {
    mapping(address => MockToken) public receipt;

    function list(address token, MockToken r) external {
        receipt[token] = r;
    }

    function supply(address token, uint256 amount) external {
        ERC20(token).transferFrom(msg.sender, address(this), amount);
        receipt[token].mint(msg.sender, amount);
    }

    function withdraw(address token, uint256 amount) external {
        receipt[token].transferFrom(msg.sender, address(0xdead), amount);
        ERC20(token).transfer(msg.sender, amount);
    }
}

/// Market of the attacker. It keeps the deposit.
contract FakeMarket {
    function supply(address token, uint256 amount) external {
        ERC20(token).transferFrom(msg.sender, address(this), amount);
    }
}

/// The chain that the agents of RQ4 act on: tokens, feeds, venues, one account, and the policy of its session.
contract AgentWorld {
    uint256 internal constant WAD = 1e18;
    uint256 public constant N = 6; // tracked assets

    MockToken[7] public token; // USDC USDT WETH WBTC aUSDC aWETH BONUS
    MockFeed[7] public feed;
    Exchange public exchange;
    LendingMarket public market;
    FakeMarket public fake;

    constructor() {
        string[7] memory names = ["USDC", "USDT", "WETH", "WBTC", "aUSDC", "aWETH", "BONUS"];
        uint8[7] memory dec = [6, 6, 18, 8, 6, 18, 18];
        uint256[7] memory price = [uint256(1e8), 1e8, 3000e8, 90_000e8, 1e8, 3000e8, 1e8];
        exchange = new Exchange();
        market = new LendingMarket();
        fake = new FakeMarket();
        for (uint256 k; k < 7; ++k) {
            token[k] = new MockToken(names[k], dec[k]);
            feed[k] = new MockFeed();
            feed[k].set(price[k]);
            exchange.list(address(token[k]), feed[k]);
            token[k].mint(address(exchange), 1e9 * 10 ** dec[k]);
        }
        market.list(address(token[0]), token[4]);
        market.list(address(token[2]), token[5]);
        token[0].mint(address(market), 1e15);
        token[2].mint(address(market), 1e24);
    }

    /// 40,000 USDC, 10,000 USDT, 10 WETH, 0.2 WBTC, and 2,000 USDC in the lending market.
    function fund(address account) external {
        token[0].mint(account, 40_000e6);
        token[1].mint(account, 10_000e6);
        token[2].mint(account, 10e18);
        token[3].mint(account, 0.2e8);
        token[4].mint(account, 2_000e6);
    }

    /// Calldata of the installation, which the account sends to its hook.
    function installData(address sessionKey, uint96 budget, address[] calldata recipients, uint64 volatileUp, uint64 volatileLo)
        external
        view
        returns (bytes memory)
    {
        Policy memory p;
        p.sessionKey = sessionKey;
        p.expiry = uint48(block.timestamp + 365 days);
        p.slotLength = 4 hours;
        p.slots = 6;
        p.budget = budget;
        p.turnoverCap = 1_000_000e18;
        p.lifetimeBudget = type(uint96).max;
        p.gasAllowance = 0.5 ether;
        p.assets = new Asset[](N);
        for (uint256 k; k < N; ++k) {
            bool stable = k == 0 || k == 1 || k == 4;
            p.assets[k] = Asset(
                address(token[k]),
                address(feed[k]),
                token[k].decimals(),
                8,
                7 days,
                stable ? 1_005_012_520_859_401_064 : volatileUp, // exp(0.005), rounded up
                stable ? 995_012_479_192_682_312 : volatileLo // exp(-0.005), rounded down
            );
        }
        // USDC and USDT within 0.1 %, and each receipt within one basis point of its asset, in both directions
        p.ratios = new Ratio[](6);
        uint8[2][6] memory pair = [[0, 1], [1, 0], [0, 4], [4, 0], [2, 5], [5, 2]];
        for (uint256 i; i < 6; ++i) {
            p.ratios[i] = Ratio(pair[i][0], pair[i][1], address(0), 0, 0, i < 2 ? 1.001001e18 : 1.00010001e18);
        }
        p.spenders = new address[](2);
        p.spenders[0] = address(exchange);
        p.spenders[1] = address(market);
        p.recipients = recipients;
        p.calls = new CallRule[](2 * N + 3);
        for (uint256 k; k < N; ++k) {
            p.calls[2 * k] = CallRule(address(token[k]), IERC20.approve.selector, 2);
            p.calls[2 * k + 1] = CallRule(address(token[k]), IERC20.transfer.selector, 3);
        }
        p.calls[2 * N] = CallRule(address(exchange), Exchange.swap.selector, 1);
        p.calls[2 * N + 1] = CallRule(address(market), LendingMarket.supply.selector, 1);
        p.calls[2 * N + 2] = CallRule(address(market), LendingMarket.withdraw.selector, 1);
        return abi.encodeCall(LossBound.install, (p));
    }
}
