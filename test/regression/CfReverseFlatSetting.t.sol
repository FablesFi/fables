// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.26;

import {Vm} from "forge-std/Vm.sol";
import {IHooks} from "v4-core/src/interfaces/IHooks.sol";
import {IPoolManager} from "v4-core/src/interfaces/IPoolManager.sol";
import {LPFeeLibrary} from "v4-core/src/libraries/LPFeeLibrary.sol";
import {TickMath} from "v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "v4-core/src/types/PoolId.sol";
import {BalanceDelta} from "v4-core/src/types/BalanceDelta.sol";
import {PoolSwapTest} from "v4-core/src/test/PoolSwapTest.sol";
import {FablesFeeEngine} from "../../src/base/FablesFeeEngine.sol";
import {FullTestBase} from "../utils/FullTestBase.sol";

/// @notice Mode 1 reads its rate from the price before the swap, so with a slope a move back to the anchor pays less
///         in pieces than in one swap. `configureCF` takes slopes above 1.0 in mode 1, up to a flat surcharge, where
///         a split pays what one swap pays. Mode 0 keeps its 1.0 bound.
contract CfReverseFlatSettingTest is FullTestBase {
    using PoolIdLibrary for PoolKey;

    bytes32 constant SWAP_TOPIC = keccak256("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)");
    uint24 constant BASE = 3_000;
    uint16 constant FLAT = type(uint16).max;
    PoolKey k;
    PoolId id;

    function setUp() public {
        _deployFull();
        deployMintAndApprove2Currencies();
        hook.setCategory(1, 0, 100_000, 100_000, "ANY");
        k = PoolKey(currency0, currency1, LPFeeLibrary.DYNAMIC_FEE_FLAG, 1, IHooks(hookAddr));
        id = k.toId();
        hook.configurePool(k, 1, BASE, BASE, 0, 50_000);
        hook.initializePool(k, TickMath.getSqrtPriceAtTick(0));
        modifyLiquidityRouter.modifyLiquidity(
            k,
            IPoolManager.ModifyLiquidityParams({
                tickLower: TickMath.MIN_TICK, tickUpper: TickMath.MAX_TICK, liquidityDelta: 1e24, salt: 0
            }),
            ""
        );
    }

    /// Swaps to the price of `limitTick`; returns the amount paid in and the fee the PoolManager charged.
    function _swapTo(bool zeroForOne, int24 limitTick) internal returns (uint256 amountIn, uint24 fee) {
        vm.recordLogs();
        BalanceDelta d = swapRouter.swap(
            k,
            IPoolManager.SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: -1e27,
                sqrtPriceLimitX96: TickMath.getSqrtPriceAtTick(limitTick)
            }),
            PoolSwapTest.TestSettings({takeClaims: false, settleUsingBurn: false}),
            ""
        );
        amountIn = zeroForOne ? uint256(uint128(-d.amount0())) : uint256(uint128(-d.amount1()));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; ++i) {
            if (logs[i].emitter == address(manager) && logs[i].topics[0] == SWAP_TOPIC) {
                (,,,,, fee) = abi.decode(logs[i].data, (int128, int128, uint160, uint128, int24, uint24));
            }
        }
    }

    /// Surcharge above the base fee, in pips of the amount in, of a move from `from` ticks above the anchor back to
    /// it in `n` equal swaps, all in the anchor's period.
    function _surcharge(uint16 kQ8, uint24 cfCap, uint16 band16, int24 from, uint256 n) internal returns (uint256) {
        uint256 snap = vm.snapshotState();
        hook.configureCF(id, 1, kQ8, cfCap, band16, 60, 60);
        hook.setCFActive(id, true, TickMath.MIN_TICK, TickMath.MAX_TICK, type(uint256).max);
        (, uint24 push) = _swapTo(false, from);
        assertEq(push, BASE, "the move away from the anchor pays the base in mode 1");
        uint256 totalIn;
        uint256 extra;
        for (uint256 i = 1; i <= n; ++i) {
            (uint256 a, uint24 f) = _swapTo(true, from - int24(int256(uint256(uint24(from)) * i / n)));
            totalIn += a;
            extra += a * (f - BASE);
        }
        vm.revertToState(snap);
        return extra / totalIn;
    }

    function test_slopeSetting_aSplitMoveBackPaysLess() public {
        assertEq(_surcharge(256, 2_500, 0, 20, 1), 2_000, "one swap: 20 ticks at 1 bp per tick");
        assertEq(_surcharge(256, 2_500, 0, 20, 2), 1_500);
        assertEq(_surcharge(256, 2_500, 0, 20, 20), 1_050, "20 swaps: (N + 1) / 2N of it");
    }

    function test_flatSetting_aSplitMoveBackPaysTheSame() public {
        assertEq(_surcharge(FLAT, 2_500, 0, 20, 1), 2_500, "one swap: cfCap");
        assertEq(_surcharge(FLAT, 2_500, 0, 20, 2), 2_500);
        assertEq(_surcharge(FLAT, 2_500, 0, 20, 4), 2_500);
        assertEq(_surcharge(FLAT, 2_500, 0, 20, 20), 2_500, "20 swaps: cfCap on every piece");
    }

    function test_flatSetting_chargesCfCapFromTheFirstTickPastTheBand() public {
        hook.configureCF(id, 1, FLAT, 1_000, 80, 60, 60); // band 5 ticks
        hook.setCFActive(id, true, TickMath.MIN_TICK, TickMath.MAX_TICK, type(uint256).max);
        _swapTo(false, 5);
        assertEq(hook.currentFee(id, true), BASE, "at the band's edge: no surcharge");
        _swapTo(false, 6);
        assertEq(hook.currentFee(id, true), BASE + 1_000, "one tick past the band: cfCap");
        assertEq(hook.currentFee(id, false), BASE, "the continuing side pays the base");
        (, uint24 back) = _swapTo(true, 0);
        assertEq(back, BASE + 1_000, "the swap pays the quoted fee");
    }

    function test_slopeBound_staysInMode0() public {
        vm.expectRevert(FablesFeeEngine.InvalidCF.selector);
        hook.configureCF(id, 0, 257, 2_500, 0, 60, 60);
        hook.configureCF(id, 0, 256, 2_500, 0, 60, 60);
        hook.configureCF(id, 1, 257, 2_500, 0, 60, 60);
        hook.configureCF(id, 1, FLAT, 2_500, 0, 60, 60);
    }
}
