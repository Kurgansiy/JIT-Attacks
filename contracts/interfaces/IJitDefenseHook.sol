// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IJitDefenseHook {
    event FeeAdjusted(uint24 oldFee, uint24 newFee, string reason);
    event JitAttackDetected(address indexed attacker, uint256 liquidityAdded, uint256 timestamp);
    event LiquidityVested(address indexed provider, uint256 amount, uint256 vestingPeriod);

    function detectJitPattern(uint256 liquidityAmount, uint256 swapSize, address provider)
        external
        view
        returns (bool isSuspicious);

    function getDynamicFee() external view returns (uint24);

    function getVestingStatus(address provider)
        external
        view
        returns (uint256 vestedAmount, uint256 totalAmount, uint256 releaseTime);

    function isJitAttacker(address user) external view returns (bool);
}
