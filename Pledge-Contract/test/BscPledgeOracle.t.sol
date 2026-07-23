// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/pledge/BscPledgeOracle.sol";
import "./mocks/MockMultiSig.t.sol";
import "./mocks/MockAggregatorV3.t.sol";

/**
 * @title BscPledgeOracleTest
 * @notice Beginner-friendly tests for manual prices and aggregator-based prices.
 */
contract BscPledgeOracleTest is Test {
    BscPledgeOracle internal oracle;

    /**
     * @notice Deploy oracle with approve-style multi-signature mock.
     */
    function setUp() public {
        oracle = new BscPledgeOracle(address(new MockMultiSigApprove()));
    }

    /**
     * @notice setPrice/getPrice should work for asset address keys.
     */
    function testSetAndGetPriceByAsset() public {
        address asset = address(0x2001);

        oracle.setPrice(asset, 123_000_000);

        assertEq(oracle.getPrice(asset), 123_000_000);
    }

    /**
     * @notice setUnderlyingPrice/getUnderlyingPrice should work for uint keys.
     */
    function testSetAndGetUnderlyingPrice() public {
        uint256 underlying = 777;

        oracle.setUnderlyingPrice(underlying, 456_000_000);

        assertEq(oracle.getUnderlyingPrice(underlying), 456_000_000);
    }

    /**
     * @notice setUnderlyingPrice should reject key 0 by design.
     */
    function testSetUnderlyingPriceZeroReverts() public {
        vm.expectRevert(bytes("underlying cannot be zero"));
        oracle.setUnderlyingPrice(0, 1);
    }

    /**
     * @notice setPrices should revert when input lengths are mismatched.
     */
    function testSetPricesLengthMismatchReverts() public {
        uint256[] memory assets = new uint256[](2);
        uint256[] memory prices = new uint256[](1);

        vm.expectRevert(bytes("input arrays' length are not equal"));
        oracle.setPrices(assets, prices);
    }

    /**
     * @notice Aggregator path should return normalized price using decimals map.
     * @dev Here token decimals = 18 and global decimals = 1, so answer is returned as-is.
     */
    function testAggregatorPricePath() public {
        address asset = address(0x2002);
        MockAggregatorV3 agg = new MockAggregatorV3(1_500_000_000);

        oracle.setDecimals(1);
        oracle.setAssetsAggregator(asset, address(agg), 18);

        assertEq(oracle.getPrice(asset), 1_500_000_000);
    }
}
