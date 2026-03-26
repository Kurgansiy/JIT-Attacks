// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

struct BlockEvent {
    uint256 blockNumber;
    uint256 timestamp;
    address[] liquidityProviders;
    uint256[] liquidityAmounts;
    uint256[] swapSizes;
    bool[] isJitAttack;
}

contract SimulationDataStore {
    BlockEvent[] internal storedHistoricalEvents;

    function addHistoricalEvent(BlockEvent calldata evt) external {
        storedHistoricalEvents.push();
        BlockEvent storage stored = storedHistoricalEvents[storedHistoricalEvents.length - 1];

        stored.blockNumber = evt.blockNumber;
        stored.timestamp = evt.timestamp;
        stored.liquidityProviders = evt.liquidityProviders;
        stored.liquidityAmounts = evt.liquidityAmounts;
        stored.swapSizes = evt.swapSizes;
        stored.isJitAttack = evt.isJitAttack;
    }

    function getHistoricalEvent(uint256 index) external view returns (BlockEvent memory) {
        require(index < storedHistoricalEvents.length, "index out of bounds");
        return storedHistoricalEvents[index];
    }

    function historicalEvents(uint256 index) external view returns (uint256 blockNumber, uint256 timestamp) {
        BlockEvent storage evt = storedHistoricalEvents[index];
        return (evt.blockNumber, evt.timestamp);
    }

    function getEventCount() external view returns (uint256) {
        return storedHistoricalEvents.length;
    }
}

contract MetricsCalculator {
    function calculateDetectionRate(uint256 truePositives, uint256 falseNegatives) external pure returns (uint256) {
        uint256 total = truePositives + falseNegatives;
        if (total == 0) {
            return 0;
        }

        return truePositives * 100 / total;
    }

    function calculateFalsePositiveRate(uint256 falsePositives, uint256 trueNegatives)
        external
        pure
        returns (uint256)
    {
        uint256 total = falsePositives + trueNegatives;
        if (total == 0) {
            return 0;
        }

        return falsePositives * 100 / total;
    }

    function calculateProfitabilityCut(uint256 profitBefore, uint256 profitAfter) external pure returns (uint256) {
        if (profitBefore == 0 || profitAfter >= profitBefore) {
            return 0;
        }

        return (profitBefore - profitAfter) * 100 / profitBefore;
    }

    function calculateLpWelfareImprovement(uint256 welfareBefore, uint256 welfareAfter)
        external
        pure
        returns (uint256)
    {
        if (welfareAfter <= welfareBefore || welfareBefore == 0) {
            return 0;
        }

        return (welfareAfter - welfareBefore) * 100 / welfareBefore;
    }
}
