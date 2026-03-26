// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Hooks} from "@uniswap/v4-core/libraries/Hooks.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/libraries/LPFeeLibrary.sol";
import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/types/PoolId.sol";
import {ModifyLiquidityParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {BalanceDelta} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {StateLibrary} from "@uniswap/v4-core/libraries/StateLibrary.sol";
import {Currency} from "@uniswap/v4-core/types/Currency.sol";
import {BaseJitDefenseHook} from "../contracts/hooks/BaseJitDefenseHook.sol";
import {Deployers} from "../lib/v4-core/test/utils/Deployers.sol";
import {MockERC20} from "solmate/src/test/utils/mocks/MockERC20.sol";

contract BaseJitDefenseHookTest is Test, Deployers {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    uint160 internal constant HOOK_FLAGS = Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_ADD_LIQUIDITY_FLAG
        | Hooks.AFTER_ADD_LIQUIDITY_FLAG | Hooks.BEFORE_REMOVE_LIQUIDITY_FLAG | Hooks.AFTER_REMOVE_LIQUIDITY_FLAG
        | Hooks.BEFORE_SWAP_FLAG;

    BaseJitDefenseHook internal hook = BaseJitDefenseHook(address(uint160(HOOK_FLAGS)));

    address internal attacker = address(0xA11CE);
    address internal honest = address(0xB0B);
    bytes32 internal secret = keccak256("jit-secret");

    function setUp() public {
        BaseJitDefenseHook impl = new BaseJitDefenseHook();
        vm.etch(address(hook), address(impl).code);

        deployFreshManagerAndRouters();
        hook.initialize(manager, address(this));

        deployMintAndApprove2Currencies();
        _fundUser(attacker);
        _fundUser(honest);

        (key,) = initPool(currency0, currency1, IHooks(address(hook)), LPFeeLibrary.DYNAMIC_FEE_FLAG, SQRT_PRICE_1_1);
        modifyLiquidityRouter.modifyLiquidity(key, LIQUIDITY_PARAMS, bytes(""));
    }

    function test_hookInitializesDynamicFeePool() public view {
        (,, , uint24 lpFee) = manager.getSlot0(key.toId());
        assertEq(lpFee, hook.baseDynamicFee());
    }

    function test_largeLiquidityRequiresPriorCommitment() public {
        ModifyLiquidityParams memory params =
            ModifyLiquidityParams({tickLower: -120, tickUpper: 120, liquidityDelta: 3 ether, salt: bytes32("atk")});

        vm.prank(attacker);
        vm.expectRevert();
        modifyLiquidityRouter.modifyLiquidity(key, params, abi.encode(attacker, secret));
    }

    function test_committedLiquidityIsLockedByVesting() public {
        ModifyLiquidityParams memory params =
            ModifyLiquidityParams({tickLower: -120, tickUpper: 120, liquidityDelta: 3 ether, salt: bytes32("atk")});

        bytes32 commitment = hook.buildCommitmentHash(attacker, key, params, secret);
        vm.prank(attacker);
        hook.commitLiquidity(commitment);

        vm.warp(block.timestamp + hook.commitmentDelay() + 1);
        vm.prank(attacker);
        modifyLiquidityRouter.modifyLiquidity(key, params, abi.encode(attacker, secret));

        vm.prank(attacker);
        vm.expectRevert();
        modifyLiquidityRouter.modifyLiquidity(
            key,
            ModifyLiquidityParams({
                tickLower: -120,
                tickUpper: 120,
                liquidityDelta: -3 ether,
                salt: bytes32("atk")
            }),
            abi.encode(attacker, bytes32(0))
        );
    }

    function test_largeSwapAfterFreshLargeLiquidityTriggersJitDefense() public {
        ModifyLiquidityParams memory params =
            ModifyLiquidityParams({tickLower: -120, tickUpper: 120, liquidityDelta: 3 ether, salt: bytes32("atk")});

        bytes32 commitment = hook.buildCommitmentHash(attacker, key, params, secret);
        vm.prank(attacker);
        hook.commitLiquidity(commitment);

        vm.warp(block.timestamp + hook.commitmentDelay() + 1);
        vm.prank(attacker);
        modifyLiquidityRouter.modifyLiquidity(key, params, abi.encode(attacker, secret));

        BalanceDelta delta = swap(
            key,
            true,
            -int256(hook.largeSwapThreshold() + 50),
            bytes("")
        );

        assertTrue(BalanceDelta.unwrap(delta) != 0);
        (,,,,, uint24 lastAppliedFee) = hook.poolRisk(key.toId());
        assertEq(lastAppliedFee, hook.elevatedDynamicFee());
        assertTrue(hook.jitAttackers(attacker));
    }

    function test_swapOutsideAttackWindowFallsBackToBaseFee() public {
        ModifyLiquidityParams memory params =
            ModifyLiquidityParams({tickLower: -120, tickUpper: 120, liquidityDelta: 3 ether, salt: bytes32("safe")});

        bytes32 commitment = hook.buildCommitmentHash(honest, key, params, secret);
        vm.prank(honest);
        hook.commitLiquidity(commitment);

        vm.warp(block.timestamp + hook.commitmentDelay() + hook.attackWindow() + 2);
        vm.prank(honest);
        modifyLiquidityRouter.modifyLiquidity(key, params, abi.encode(honest, secret));

        vm.warp(block.timestamp + hook.attackWindow() + 1);
        swap(key, true, -int256(hook.largeSwapThreshold() + 25), bytes(""));

        (,,,,, uint24 lastAppliedFee) = hook.poolRisk(key.toId());
        assertEq(lastAppliedFee, hook.baseDynamicFee());
        assertFalse(hook.jitAttackers(honest));
    }

    function _fundUser(address user) internal {
        vm.startPrank(address(this));
        MockERC20(Currency.unwrap(currency0)).transfer(user, 1e24);
        MockERC20(Currency.unwrap(currency1)).transfer(user, 1e24);
        vm.stopPrank();

        vm.startPrank(user);
        MockERC20(Currency.unwrap(currency0)).approve(address(modifyLiquidityRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(modifyLiquidityRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency0)).approve(address(swapRouter), type(uint256).max);
        MockERC20(Currency.unwrap(currency1)).approve(address(swapRouter), type(uint256).max);
        vm.stopPrank();
    }
}
