// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IAggregatorV3} from "../interfaces/IKerb.sol";

/// @dev Chainlink AVAX/USD stand-in for tests (8 decimals like the Fuji feed).
contract MockAggregator is IAggregatorV3 {
    int256 public answer;
    uint256 public updatedAt;
    uint8 public immutable dec;
    uint80 public roundId;

    constructor(int256 initialAnswer, uint8 decimals_) {
        answer = initialAnswer;
        dec = decimals_;
        updatedAt = block.timestamp;
        roundId = 1;
    }

    function decimals() external view returns (uint8) {
        return dec;
    }

    function set(int256 newAnswer) external {
        answer = newAnswer;
        updatedAt = block.timestamp;
        roundId++;
    }

    function setUpdatedAt(uint256 ts) external {
        updatedAt = ts;
    }

    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (roundId, answer, updatedAt, updatedAt, roundId);
    }
}
