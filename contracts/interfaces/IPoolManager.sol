// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

interface IPoolManager {
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    function updateDynamicLPFee(PoolKey calldata key, uint24 newDynamicLPFee) external;
}
