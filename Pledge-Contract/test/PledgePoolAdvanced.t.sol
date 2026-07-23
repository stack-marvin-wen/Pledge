// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";

import "../src/pledge/PledgePool.sol";
import "../src/pledge/BscPledgeOracle.sol";
import "./mocks/MockMultiSig.t.sol";
import "./mocks/TestERC20.t.sol";
import "./mocks/TestSwapRouter.t.sol";

/**
 * @title TestDebtToken
 * @notice Simple debt token mock that matches the IDebtToken interface used by PledgePool.
 */
contract TestDebtToken is IDebtToken {
    mapping(address => uint256) private balances;
    uint256 private supply;

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function totalSupply() external view returns (uint256) {
        return supply;
    }

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
        supply += amount;
    }

    function burn(address from, uint256 amount) external {
        require(balances[from] >= amount, "TestDebtToken: insufficient balance");
        balances[from] -= amount;
        supply -= amount;
    }
}

/**
 * @title PledgePoolAdvancedTest
 * @notice More practical tests that cover boundary failures and finish/liquidate fund allocation.
 */
contract PledgePoolAdvancedTest is Test {
    uint256 internal constant BASE_DECIMAL = 1e8;

    address internal feeCollector = address(0xFEE1);
    address internal lender = address(0xAAA1);
    address internal borrower = address(0xBBB1);

    MockMultiSigApprove internal msApprove;
    BscPledgeOracle internal oracle;
    TestSwapRouter internal router;
    TestERC20 internal lendToken;
    TestERC20 internal borrowToken;
    TestDebtToken internal spToken;
    TestDebtToken internal jpToken;
    PledgePool internal pool;

    /**
     * @notice Deploy all dependencies used by each test case.
     */
    function setUp() public {
        msApprove = new MockMultiSigApprove();
        oracle = new BscPledgeOracle(address(msApprove));

        lendToken = new TestERC20("LendToken", "LEND");
        borrowToken = new TestERC20("BorrowToken", "BORR");
        router = new TestSwapRouter(address(0xC0FFEE));

        spToken = new TestDebtToken();
        jpToken = new TestDebtToken();

        pool = new PledgePool(
            address(oracle),
            address(router),
            payable(feeCollector),
            address(msApprove)
        );

        // Configure oracle prices as 1:1 (both 1e8 scale) to keep calculations intuitive.
        oracle.setUnderlyingPrice(uint256(uint160(address(lendToken))), 1e8);
        oracle.setUnderlyingPrice(uint256(uint160(address(borrowToken))), 1e8);
    }

    /**
     * @notice Create one standard pool used by multiple tests.
     * @return poolId Newly created pool id.
     */
    function _createDefaultPool() internal returns (uint256 poolId) {
        pool.createPoolInfo(
            block.timestamp + 1 days,
            block.timestamp + 2 days,
            0, // interestRate = 0 to simplify finish/liquidate arithmetic
            1_000 ether,
            2 * BASE_DECIMAL, // mortgage rate = 200%
            address(lendToken),
            address(borrowToken),
            address(spToken),
            address(jpToken),
            20_000_000
        );
        return 0;
    }

    /**
     * @notice Mint/approve/deposit lend and borrow tokens for a pool.
     */
    function _seedBothSides(uint256 poolId, uint256 lendAmount, uint256 borrowAmount) internal {
        lendToken.mint(lender, lendAmount);
        vm.startPrank(lender);
        lendToken.approve(address(pool), type(uint256).max);
        pool.depositLend(poolId, lendAmount);
        vm.stopPrank();

        borrowToken.mint(borrower, borrowAmount);
        vm.startPrank(borrower);
        borrowToken.approve(address(pool), type(uint256).max);
        pool.depositBorrow(poolId, borrowAmount);
        vm.stopPrank();
    }

    /**
     * @notice Boundary case: depositLend should fail if amount is below current minAmount.
     */
    function testDepositLendRevertsWhenBelowMinAmount() public {
        uint256 poolId = _createDefaultPool();

        // Deposit less than default minAmount (100e18).
        lendToken.mint(lender, 1 ether);
        vm.startPrank(lender);
        lendToken.approve(address(pool), type(uint256).max);
        vm.expectRevert();
        pool.depositLend(poolId, 1 ether);
        vm.stopPrank();
    }

    /**
     * @notice Boundary case: depositLend should fail after pool endTime is reached.
     */
    function testDepositLendRevertsAfterEndTime() public {
        uint256 poolId = _createDefaultPool();

        // Move chain time beyond endTime.
        vm.warp(block.timestamp + 3 days);

        lendToken.mint(lender, 200 ether);
        vm.startPrank(lender);
        lendToken.approve(address(pool), type(uint256).max);
        vm.expectRevert(bytes("Less than this time"));
        pool.depositLend(poolId, 200 ether);
        vm.stopPrank();
    }

    /**
     * @notice Boundary case: refundLend can only be called once per user.
     */
    function testRefundLendRevertsOnSecondCall() public {
        uint256 poolId = _createDefaultPool();

        // Make lend larger than settled lend by keeping borrow side relatively small.
        _seedBothSides(poolId, 200 ether, 100 ether);

        vm.warp(block.timestamp + 3 days);
        pool.settle(poolId);

        vm.prank(lender);
        pool.refundLend(poolId);

        vm.prank(lender);
        vm.expectRevert(bytes("refundLend: repeat refund"));
        pool.refundLend(poolId);
    }

    /**
     * @notice Boundary case: claimLend can only be claimed once per user.
     */
    function testClaimLendRevertsOnSecondCall() public {
        uint256 poolId = _createDefaultPool();

        _seedBothSides(poolId, 200 ether, 400 ether);

        vm.warp(block.timestamp + 3 days);
        pool.settle(poolId);

        vm.prank(lender);
        pool.claimLend(poolId);

        vm.prank(lender);
        vm.expectRevert();
        pool.claimLend(poolId);
    }

    /**
     * @notice Practical path: finish should allocate fees and transition state to FINISH.
     * @dev Asserts both fee transfer and pool data accounting.
     */
    function testFinishDistributesFundsAndUpdatesState() public {
        uint256 poolId = _createDefaultPool();

        // 200 lend vs 400 borrow gives settleAmountLend=200, settleAmountBorrow=400 under 1:1 prices.
        _seedBothSides(poolId, 200 ether, 400 ether);

        // Set fees to 10% each.
        pool.setFee(10_000_000, 10_000_000);

        // Router needs lend tokens to pay swap output back to pool.
        lendToken.mint(address(router), 1_000 ether);

        vm.warp(block.timestamp + 1 days + 1);
        pool.settle(poolId);

        vm.warp(block.timestamp + 2 days + 1);
        pool.finish(poolId);

        // State should be FINISH.
        assertEq(pool.getPoolState(poolId), uint256(PledgePool.PoolState.FINISH));

        // Read pooled data and verify distribution arithmetic.
        (
            uint256 settleAmountLend,
            uint256 settleAmountBorrow,
            uint256 finishAmountLend,
            uint256 finishAmountBorrow,
            uint256 liquidationAmountLend,
            uint256 liquidationAmountBorrow
        ) = pool.poolDataInfo(poolId);

        // Expected from this setup:
        // lendAmount=200, sellAmount=220, swapOut=220 -> lend fee=20 -> finishAmountLend=200
        // remianNowBorrow=400-220=180, borrow fee=18 -> finishAmountBorrow=162
        assertEq(settleAmountLend, 200 ether);
        assertEq(settleAmountBorrow, 400 ether);
        assertEq(finishAmountLend, 200 ether);
        assertEq(finishAmountBorrow, 162 ether);
        assertEq(liquidationAmountLend, 0);
        assertEq(liquidationAmountBorrow, 0);

        // Fee collector should receive both lend fee and borrow fee.
        assertEq(lendToken.balanceOf(feeCollector), 20 ether);
        assertEq(borrowToken.balanceOf(feeCollector), 18 ether);
    }

    /**
     * @notice Practical path: liquidate should allocate fees and transition state to LIQUIDATION.
     */
    function testLiquidateDistributesFundsAndUpdatesState() public {
        uint256 poolId = _createDefaultPool();

        _seedBothSides(poolId, 200 ether, 400 ether);

        pool.setFee(10_000_000, 10_000_000);
        lendToken.mint(address(router), 1_000 ether);

        vm.warp(block.timestamp + 1 days + 1);
        pool.settle(poolId);

        pool.liquidate(poolId);

        // State should be LIQUIDATION.
        assertEq(pool.getPoolState(poolId), uint256(PledgePool.PoolState.LIQUIDATION));

        // Read liquidation accounting.
        (
            uint256 settleAmountLend,
            uint256 settleAmountBorrow,
            uint256 finishAmountLend,
            uint256 finishAmountBorrow,
            uint256 liquidationAmountLend,
            uint256 liquidationAmountBorrow
        ) = pool.poolDataInfo(poolId);

        assertEq(settleAmountLend, 200 ether);
        assertEq(settleAmountBorrow, 400 ether);
        assertEq(finishAmountLend, 0);
        assertEq(finishAmountBorrow, 0);
        assertEq(liquidationAmountLend, 200 ether);
        assertEq(liquidationAmountBorrow, 162 ether);

        // Fee collector should receive same fee amounts under this setup.
        assertEq(lendToken.balanceOf(feeCollector), 20 ether);
        assertEq(borrowToken.balanceOf(feeCollector), 18 ether);
    }
}
