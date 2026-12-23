// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {World, ExpWad} from "./World.sol";
import "./mocks/Mocks.sol";
import "./variants/Variants.sol";

interface IEnzymePolicy {
    function addFundSettings(address fund, bytes calldata settings) external;
    function validateRule(address fund, uint8 hook, bytes calldata args) external returns (bool);
}

interface IDhedgeAccumulator {
    struct SwapData {
        address srcAsset;
        address dstAsset;
        uint256 srcAmount;
        uint256 dstAmount;
    }

    function updateSlippageImpact(address manager, address router, SwapData calldata d) external;
    function getCumulativeSlippageImpact(address manager) external view returns (uint128);
}

/// Bytecode compiled from the unmodified sources of the two deployed limits, see scripts/setup.sh.
/// This contract plays the parts of the surrounding protocol that the limits call: the price source
/// (backed by the same feeds that our hook reads), the address list, and the guard registry.
abstract contract LegacyWorld is World {
    IEnzymePolicy internal enzyme;
    IDhedgeAccumulator internal dhedge;
    mapping(address => uint256) internal indexOf;

    function deployLegacy() internal {
        for (uint256 k; k < 4; ++k) indexOf[address(token[k])] = k + 1;
        // tolerance period of 7 days, as documented by Enzyme
        enzyme = IEnzymePolicy(
            _create(
                "out-legacy/CumulativeSlippageTolerancePolicy.bin",
                abi.encode(address(this), address(this), address(this), address(token[WETH]), 1, 7 days, 7 days, 2 days)
            )
        );
        enzyme.addFundSettings(address(account), abi.encode(uint64(0.05e18)));
        // decay time of 24 hours and cap of 5 percent
        dhedge = IDhedgeAccumulator(
            _create("out-legacy/SlippageAccumulator.bin", abi.encode(address(this), uint64(1 days), uint128(5e4)))
        );
    }

    function _create(string memory path, bytes memory args) private returns (address a) {
        bytes memory code = abi.encodePacked(vm.parseBytes(string.concat("0x", vm.trim(vm.readFile(path)))), args);
        assembly {
            a := create(0, add(code, 32), mload(code))
        }
        require(a != address(0), "create");
    }

    // price source of Enzyme: value of `amount` of `base` in units of `quote`
    function calcCanonicalAssetValue(address base, uint256 amount, address quote) external view returns (uint256) {
        (uint256 b, uint256 q) = (indexOf[base] - 1, indexOf[quote] - 1);
        return amount * uint256(feed[b].answer()) * wholeUnit[q] / (uint256(feed[q].answer()) * wholeUnit[b]);
    }

    // address list of Enzyme: no adapter is exempt
    function isInList(uint256, address) external pure returns (bool) {
        return false;
    }

    // registry of dHEDGE
    function getContractGuard(address) external view returns (address) {
        return address(this);
    }

    function isSupportedAsset(address a) external view returns (bool) {
        return indexOf[a] != 0;
    }

    function getAssetPrice(address a) external view returns (uint256) {
        return uint256(feed[indexOf[a] - 1].answer()) * 1e10;
    }

    /// Feeds one swap to both limits, and returns their decisions.
    function legacySwap(uint256 i, uint256 x, uint256 o, uint256 y) internal returns (bool okE, bool okD) {
        try enzyme.validateRule(address(account), 0, _enzymeArgs(i, x, o, y)) returns (bool r) {
            okE = r;
        } catch {}
        IDhedgeAccumulator.SwapData memory d = IDhedgeAccumulator.SwapData(address(token[i]), address(token[o]), x, y);
        try dhedge.updateSlippageImpact(address(this), address(pool), d) {
            okD = true;
        } catch {}
    }

    function _single(address a, uint256 v) private pure returns (address[] memory aa, uint256[] memory vv) {
        aa = new address[](1);
        vv = new uint256[](1);
        (aa[0], vv[0]) = (a, v);
    }

    function _enzymeArgs(uint256 i, uint256 x, uint256 o, uint256 y) private view returns (bytes memory) {
        (address[] memory inA, uint256[] memory inV) = _single(address(token[o]), y);
        (address[] memory outA, uint256[] memory outV) = _single(address(token[i]), x);
        return abi.encode(address(this), address(pool), bytes4(0), inA, inV, outA, outV);
    }
}

contract LegacyTest is LegacyWorld {
    function setUp() public {
        build(new NoLimit());
        deployLegacy();
    }

    /// The limits work as documented: a swap that loses 6 percent is refused, one that loses 3 percent is counted.
    function test_legacyLimitsCountVisibleLosses() public {
        uint256 x = 10 ether;
        (bool e, bool d) = legacySwap(WETH, x, USDC, atOracle(WETH, x, USDC, 0.97e18));
        assertTrue(e && d);
        assertApproxEqAbs(dhedge.getCumulativeSlippageImpact(address(this)), 3e4, 1);
        (e, d) = legacySwap(WETH, x, USDC, atOracle(WETH, x, USDC, 0.94e18));
        assertFalse(e || d);
    }

    /// Theorem 1 on deployed code: the whole position is swapped back and forth at the oracle rate while
    /// the oracle error alternates by half a percent. Both limits record nothing, and the value decays.
    function test_oracleSpreadDrainIsInvisibleToLegacyLimits() public {
        uint256 position = 1_000_000e6; // in USDC
        uint256 start = position;
        uint256 rounds = 100;
        for (uint256 j; j < rounds; ++j) {
            if (j % 2 == 0) {
                setError(WETH, -0.005e18); // oracle too high: USDC buys too little WETH
                uint256 y = atOracle(USDC, position, WETH, WAD);
                (bool e, bool d) = legacySwap(USDC, position, WETH, y);
                assertTrue(e && d);
                position = y;
            } else {
                setError(WETH, 0.005e18);
                uint256 y = atOracle(WETH, position, USDC, WAD);
                (bool e, bool d) = legacySwap(WETH, position, USDC, y);
                assertTrue(e && d);
                position = y;
            }
        }
        // rounding of integer amounts may be charged, at most a few parts per million in total
        assertLe(dhedge.getCumulativeSlippageImpact(address(this)), 200);
        // Corollary 1: the retained fraction is exp(-100 * 0.5%)
        assertApproxEqRel(position * WAD / start, ExpWad.exp(-0.5e18), 1e14);
    }

    /// Writes the value left after every round for several sizes of the oracle error, with the slippage
    /// that each limit has recorded. A round is one swap of the whole position at the oracle rate.
    function test_writeDrainCurves() public {
        vm.createDir("results/rq2", true);
        string memory path = "results/rq2/legacy_drain.csv";
        vm.writeFile(path, "error_bp,round,value_left,enzyme_accepts,dhedge_accepts,dhedge_recorded\n");
        uint256[3] memory bp = [uint256(15), 50, 100];
        for (uint256 b; b < 3; ++b) {
            uint256 id = vm.snapshotState();
            uint256 position = 1_000_000e6;
            for (uint256 j; j <= 200; ++j) {
                if (j % 2 == 0) {
                    vm.writeLine(path, drainRow(bp[b], j, position));
                }
                position = drainRound(j, position, int256(bp[b] * 1e14));
            }
            vm.revertToState(id);
        }
    }

    function drainRound(uint256 j, uint256 position, int256 err) internal returns (uint256 y) {
        (uint256 i, uint256 o) = j % 2 == 0 ? (USDC, WETH) : (WETH, USDC);
        setError(WETH, j % 2 == 0 ? -err : err);
        y = atOracle(i, position, o, WAD);
        (accE, accD) = legacySwap(i, position, o, y);
    }

    bool internal accE = true;
    bool internal accD = true;

    function drainRow(uint256 bp, uint256 j, uint256 position) internal view returns (string memory) {
        string memory s = string.concat(vm.toString(bp), ",", vm.toString(j), ",", vm.toString(position), ",");
        s = string.concat(s, accE ? "1," : "0,", accD ? "1," : "0,");
        return string.concat(s, vm.toString(uint256(dhedge.getCumulativeSlippageImpact(address(this)))));
    }
}
