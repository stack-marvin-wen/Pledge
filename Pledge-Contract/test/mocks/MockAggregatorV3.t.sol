// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

/**
 * @title MockAggregatorV3
 * @notice Minimal Chainlink-like aggregator for oracle tests.
 */
contract MockAggregatorV3 {
    int256 private _answer;

    constructor(int256 initialAnswer) {
        _answer = initialAnswer;
    }

    function setAnswer(int256 newAnswer) external {
        _answer = newAnswer;
    }

    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (1, _answer, block.timestamp, block.timestamp, 1);
    }
}
