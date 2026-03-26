// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

library JitDetectionLibrary {
    uint256 internal constant BPS = 10_000;

    struct DetectionConfig {
        uint256 suspiciousLiquidityShareBps;
        uint256 minSwapSize;
        uint256 vestingPeriod;
        uint256 cooldownPeriod;
    }

    struct Observation {
        uint256 liquidityAddedAt;
        uint256 lastRemovedAt;
        uint256 lastAddedBlock;
        uint256 liquidityAmount;
        uint256 lastSwapSize;
        uint256 suspicionScore;
    }

    function computeLiquidityShareBps(uint256 liquidityAmount, uint256 swapSize) internal pure returns (uint256) {
        if (swapSize == 0) {
            return 0;
        }

        return liquidityAmount * BPS / swapSize;
    }

    function detectJitPattern(
        Observation memory observation,
        DetectionConfig memory config,
        uint256 liquidityAmount,
        uint256 swapSize,
        uint256 currentTimestamp,
        uint256 currentBlock
    ) internal pure returns (bool suspicious, uint256 score) {
        if (swapSize < config.minSwapSize) {
            return (false, 0);
        }

        uint256 shareBps = computeLiquidityShareBps(liquidityAmount, swapSize);
        if (shareBps < config.suspiciousLiquidityShareBps) {
            return (false, 0);
        }

        score = shareBps;

        if (observation.liquidityAddedAt != 0 && currentTimestamp <= observation.liquidityAddedAt + config.vestingPeriod) {
            score += 2_000;
        }

        if (observation.lastAddedBlock == currentBlock) {
            score += 1_500;
        }

        if (observation.lastRemovedAt != 0 && currentTimestamp <= observation.lastRemovedAt + config.cooldownPeriod) {
            score += 500;
        }

        suspicious = score >= config.suspiciousLiquidityShareBps;
    }

    function vestedAmount(
        uint256 totalAmount,
        uint256 liquidityAddedAt,
        uint256 currentTimestamp,
        uint256 vestingPeriod
    ) internal pure returns (uint256) {
        if (totalAmount == 0) {
            return 0;
        }
        if (currentTimestamp <= liquidityAddedAt) {
            return 0;
        }
        if (vestingPeriod == 0 || currentTimestamp >= liquidityAddedAt + vestingPeriod) {
            return totalAmount;
        }

        return totalAmount * (currentTimestamp - liquidityAddedAt) / vestingPeriod;
    }

    function dynamicFeeFromScore(uint24 baseFee, uint24 maxFeeIncrease, uint256 score) internal pure returns (uint24) {
        if (score == 0) {
            return baseFee;
        }

        uint256 increment = maxFeeIncrease * score / BPS;
        if (increment > maxFeeIncrease) {
            increment = maxFeeIncrease;
        }

        return uint24(uint256(baseFee) + increment);
    }
}
