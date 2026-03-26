// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IHooks} from "@uniswap/v4-core/interfaces/IHooks.sol";
import {IPoolManager} from "@uniswap/v4-core/interfaces/IPoolManager.sol";
import {PoolKey} from "@uniswap/v4-core/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/types/PoolId.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/types/PoolOperation.sol";
import {BalanceDelta, BalanceDeltaLibrary} from "@uniswap/v4-core/types/BalanceDelta.sol";
import {BeforeSwapDelta, BeforeSwapDeltaLibrary} from "@uniswap/v4-core/types/BeforeSwapDelta.sol";
import {LPFeeLibrary} from "@uniswap/v4-core/libraries/LPFeeLibrary.sol";

contract BaseJitDefenseHook is IHooks {
    using PoolIdLibrary for PoolKey;

    error OnlyOwner();
    error OnlyPoolManager();
    error AlreadyInitialized();
    error MissingCommitment();
    error CommitmentNotReady();
    error PositionStillVesting(uint256 unlockTimestamp);

    event CommitmentRegistered(address indexed provider, uint256 validAfter);
    event LiquidityLocked(bytes32 indexed positionId, address indexed provider, uint256 unlockTimestamp);
    event JitSignalRaised(PoolId indexed poolId, address indexed provider, uint256 liquidityDelta, uint256 swapAmount);
    event JitProviderFlagged(address indexed provider, PoolId indexed poolId);

    struct Commitment {
        bytes32 commitmentHash;
        uint64 validAfter;
    }

    struct PositionLock {
        address provider;
        uint64 addedAt;
        uint64 unlockAt;
        uint256 liquidityDelta;
        bool exists;
    }

    struct PoolRiskState {
        address recentProvider;
        uint64 recentLiquidityAt;
        uint64 recentLiquidityBlock;
        uint256 recentLiquidityDelta;
        uint64 lastSwapAt;
        uint24 lastAppliedFee;
    }

    struct HookContext {
        address provider;
        bytes32 secret;
    }

    IPoolManager public manager;
    address public owner;
    bool public initialized;

    uint256 public vestingPeriod;
    uint256 public commitmentDelay;
    uint256 public attackWindow;
    uint256 public jitLiquidityThreshold;
    uint256 public largeSwapThreshold;

    uint24 public baseDynamicFee;
    uint24 public elevatedDynamicFee;

    mapping(address => Commitment) public commitments;
    mapping(bytes32 => PositionLock) public positionLocks;
    mapping(address => bool) public jitAttackers;
    mapping(PoolId => PoolRiskState) public poolRisk;

    modifier onlyOwner() {
        if (msg.sender != owner) revert OnlyOwner();
        _;
    }

    modifier onlyPoolManager() {
        if (msg.sender != address(manager)) revert OnlyPoolManager();
        _;
    }

    function initialize(IPoolManager _manager, address _owner) external {
        if (initialized) revert AlreadyInitialized();

        manager = _manager;
        owner = _owner;
        initialized = true;

        vestingPeriod = 1 hours;
        commitmentDelay = 5 minutes;
        attackWindow = 10 minutes;
        jitLiquidityThreshold = 2 ether;
        largeSwapThreshold = 100;
        baseDynamicFee = 500;
        elevatedDynamicFee = 7_500;
    }

    function commitLiquidity(bytes32 commitmentHash) external {
        commitments[msg.sender] =
            Commitment({commitmentHash: commitmentHash, validAfter: uint64(block.timestamp + commitmentDelay)});
        emit CommitmentRegistered(msg.sender, block.timestamp + commitmentDelay);
    }

    function buildCommitmentHash(
        address provider,
        PoolKey memory key,
        ModifyLiquidityParams memory params,
        bytes32 secret
    ) public pure returns (bytes32) {
        return keccak256(
            abi.encode(provider, key.toId(), params.tickLower, params.tickUpper, params.liquidityDelta, params.salt, secret)
        );
    }

    function getPositionLock(address provider, PoolKey memory key, ModifyLiquidityParams memory params)
        external
        view
        returns (PositionLock memory)
    {
        return positionLocks[_positionId(provider, key, params)];
    }

    function setThresholds(
        uint256 _vestingPeriod,
        uint256 _commitmentDelay,
        uint256 _attackWindow,
        uint256 _jitLiquidityThreshold,
        uint256 _largeSwapThreshold
    ) external onlyOwner {
        vestingPeriod = _vestingPeriod;
        commitmentDelay = _commitmentDelay;
        attackWindow = _attackWindow;
        jitLiquidityThreshold = _jitLiquidityThreshold;
        largeSwapThreshold = _largeSwapThreshold;
    }

    function setFees(uint24 _baseDynamicFee, uint24 _elevatedDynamicFee) external onlyOwner {
        LPFeeLibrary.validate(_baseDynamicFee);
        LPFeeLibrary.validate(_elevatedDynamicFee);
        baseDynamicFee = _baseDynamicFee;
        elevatedDynamicFee = _elevatedDynamicFee;
    }

    function beforeInitialize(address, PoolKey calldata, uint160) external pure override returns (bytes4) {
        return IHooks.beforeInitialize.selector;
    }

    function afterInitialize(address, PoolKey calldata key, uint160, int24)
        external
        override
        onlyPoolManager
        returns (bytes4)
    {
        manager.updateDynamicLPFee(key, baseDynamicFee);
        return IHooks.afterInitialize.selector;
    }

    function beforeAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata hookData
    ) external override onlyPoolManager returns (bytes4) {
        if (params.liquidityDelta > 0 && uint256(params.liquidityDelta) >= jitLiquidityThreshold) {
            HookContext memory ctx = _decodeHookData(sender, hookData);
            Commitment memory commit = commitments[ctx.provider];

            if (commit.commitmentHash == bytes32(0)) revert MissingCommitment();
            if (block.timestamp < commit.validAfter) revert CommitmentNotReady();

            bytes32 expected = buildCommitmentHash(ctx.provider, key, params, ctx.secret);
            if (expected != commit.commitmentHash) revert MissingCommitment();

            delete commitments[ctx.provider];
        }

        return IHooks.beforeAddLiquidity.selector;
    }

    function afterAddLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta,
        BalanceDelta,
        bytes calldata hookData
    ) external override onlyPoolManager returns (bytes4, BalanceDelta) {
        if (params.liquidityDelta > 0) {
            HookContext memory ctx = _decodeHookData(sender, hookData);
            bytes32 id = _positionId(ctx.provider, key, params);

            positionLocks[id] = PositionLock({
                provider: ctx.provider,
                addedAt: uint64(block.timestamp),
                unlockAt: uint64(block.timestamp + vestingPeriod),
                liquidityDelta: uint256(params.liquidityDelta),
                exists: true
            });

            emit LiquidityLocked(id, ctx.provider, block.timestamp + vestingPeriod);

            if (uint256(params.liquidityDelta) >= jitLiquidityThreshold) {
                PoolId poolId = key.toId();
                PoolRiskState storage risk = poolRisk[poolId];
                risk.recentProvider = ctx.provider;
                risk.recentLiquidityAt = uint64(block.timestamp);
                risk.recentLiquidityBlock = uint64(block.number);
                risk.recentLiquidityDelta = uint256(params.liquidityDelta);
            }
        }

        return (IHooks.afterAddLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    function beforeRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        bytes calldata hookData
    ) external override onlyPoolManager returns (bytes4) {
        HookContext memory ctx = _decodeHookData(sender, hookData);
        bytes32 id = _positionId(ctx.provider, key, params);
        PositionLock memory lock = positionLocks[id];

        if (lock.exists && block.timestamp < lock.unlockAt) {
            revert PositionStillVesting(lock.unlockAt);
        }
        if (jitAttackers[ctx.provider]) {
            revert MissingCommitment();
        }

        return IHooks.beforeRemoveLiquidity.selector;
    }

    function afterRemoveLiquidity(
        address sender,
        PoolKey calldata key,
        ModifyLiquidityParams calldata params,
        BalanceDelta,
        BalanceDelta,
        bytes calldata hookData
    ) external override onlyPoolManager returns (bytes4, BalanceDelta) {
        HookContext memory ctx = _decodeHookData(sender, hookData);
        delete positionLocks[_positionId(ctx.provider, key, params)];

        PoolRiskState storage risk = poolRisk[key.toId()];
        if (risk.recentProvider == ctx.provider && risk.lastSwapAt != 0 && block.timestamp <= risk.lastSwapAt + attackWindow) {
            jitAttackers[ctx.provider] = true;
            emit JitProviderFlagged(ctx.provider, key.toId());
        }

        return (IHooks.afterRemoveLiquidity.selector, BalanceDeltaLibrary.ZERO_DELTA);
    }

    function beforeSwap(address, PoolKey calldata key, SwapParams calldata params, bytes calldata)
        external
        override
        onlyPoolManager
        returns (bytes4, BeforeSwapDelta, uint24)
    {
        PoolId poolId = key.toId();
        PoolRiskState storage risk = poolRisk[poolId];
        risk.lastSwapAt = uint64(block.timestamp);

        uint256 absAmount = params.amountSpecified < 0 ? uint256(-params.amountSpecified) : uint256(params.amountSpecified);
        uint24 feeOverride;

        if (
            absAmount >= largeSwapThreshold && risk.recentLiquidityAt != 0
                && block.timestamp <= risk.recentLiquidityAt + attackWindow
        ) {
            feeOverride = elevatedDynamicFee | LPFeeLibrary.OVERRIDE_FEE_FLAG;
            risk.lastAppliedFee = elevatedDynamicFee;
            jitAttackers[risk.recentProvider] = true;
            emit JitSignalRaised(poolId, risk.recentProvider, risk.recentLiquidityDelta, absAmount);
            emit JitProviderFlagged(risk.recentProvider, poolId);
        } else {
            feeOverride = baseDynamicFee | LPFeeLibrary.OVERRIDE_FEE_FLAG;
            risk.lastAppliedFee = baseDynamicFee;
        }

        return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, feeOverride);
    }

    function afterSwap(address, PoolKey calldata, SwapParams calldata, BalanceDelta, bytes calldata)
        external
        pure
        override
        returns (bytes4, int128)
    {
        return (IHooks.afterSwap.selector, 0);
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        pure
        override
        returns (bytes4)
    {
        return IHooks.beforeDonate.selector;
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        pure
        override
        returns (bytes4)
    {
        return IHooks.afterDonate.selector;
    }

    function _positionId(address provider, PoolKey memory key, ModifyLiquidityParams memory params)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encode(provider, key.toId(), params.tickLower, params.tickUpper, params.salt));
    }

    function _decodeHookData(address fallbackProvider, bytes calldata hookData)
        internal
        pure
        returns (HookContext memory ctx)
    {
        if (hookData.length == 0) {
            ctx.provider = fallbackProvider;
            return ctx;
        }

        (ctx.provider, ctx.secret) = abi.decode(hookData, (address, bytes32));
    }
}
