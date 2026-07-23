// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";

import "../src/pledge/PledgePool.sol";
import "../src/interface/IBscPledgeOracle.sol";
import "../src/interface/IDebtToken.sol";

/**
 * @title MockMultiSignatureApprove
 * @notice A minimal mock that always approves any call guarded by validCall.
 */
contract MockMultiSignatureApprove {
    function getValidSignature(bytes32, uint256) external pure returns (uint256) {
        return 1;
    }
}

/**
 * @title MockMultiSignatureReject
 * @notice A minimal mock that always rejects calls guarded by validCall.
 */
contract MockMultiSignatureReject {
    function getValidSignature(bytes32, uint256) external pure returns (uint256) {
        return 0;
    }
}

/**
 * @title MockOracle
 * @notice A simple oracle implementation used only for tests.
 */
contract MockOracle is IBscPledgeOracle {
    uint256 public constant DEFAULT_PRICE = 1e8;

    function getPrice(address) external pure returns (uint256) {
        return DEFAULT_PRICE;
    }

    function getUnderlyingPrice(uint256) external pure returns (uint256) {
        return DEFAULT_PRICE;
    }

    function getPrices(uint256[] calldata assets) external pure returns (uint256[] memory) {
        uint256[] memory prices = new uint256[](assets.length);
        for (uint256 i = 0; i < assets.length; i++) {
            prices[i] = DEFAULT_PRICE;
        }
        return prices;
    }
}

/**
 * @title MockDebtToken
 * @notice A minimal ERC20-like debt token used for pool configuration tests.
 * @dev This intentionally skips access control because tests focus on PledgePool behavior.
 */
contract MockDebtToken is IDebtToken {
    mapping(address => uint256) private _balances;
    uint256 private _totalSupply;

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
        _totalSupply += amount;
    }

    function burn(address from, uint256 amount) external {
        require(_balances[from] >= amount, "MockDebtToken: insufficient balance");
        _balances[from] -= amount;
        _totalSupply -= amount;
    }
}

/**
 * @title PledgePoolTest
 * @notice Beginner-friendly tests for basic PledgePool flows.
 */
contract PledgePoolTest is Test {
    PledgePool internal pool;
    MockOracle internal oracle;
    MockMultiSignatureApprove internal msApprove;
    MockDebtToken internal spToken;
    MockDebtToken internal jpToken;

    address internal constant SWAP_ROUTER = address(0x1234);
    address internal constant LEND_TOKEN = address(0); // ETH path
    address internal constant BORROW_TOKEN = address(0xB0B0);

    /**
     * @notice Deploy shared test dependencies once before each test.
     */
    function setUp() public {
        oracle = new MockOracle();
        msApprove = new MockMultiSignatureApprove();
        spToken = new MockDebtToken();
        jpToken = new MockDebtToken();

        pool = new PledgePool(
            address(oracle),
            SWAP_ROUTER,
            payable(address(this)),
            address(msApprove)
        );
    }

    /**
     * @notice Verify createPoolInfo writes expected base configuration.
     */
    function testCreatePoolInfoStoresConfig() public {
        uint256 settleTime = block.timestamp + 1 days;
        uint256 endTime = block.timestamp + 2 days;

        pool.createPoolInfo(
            settleTime,
            endTime,
            10_000, // interestRate in 1e8 scale style used by contract
            1_000 ether,
            150_000_000, // mortgage ratio example
            LEND_TOKEN,
            BORROW_TOKEN,
            address(spToken),
            address(jpToken),
            20_000_000 // auto liquidation threshold
        );

        // Pool count should increase after one successful creation.
        assertEq(pool.poolLength(), 1);

        // Read state via helper and ensure initial state is MATCH (=0 in enum order).
        assertEq(pool.getPoolState(0), uint256(PledgePool.PoolState.MATCH));

        // Read selected fields from generated struct getter for extra confidence.
        (
            uint256 gotSettleTime,
            uint256 gotEndTime,
            ,
            uint256 gotMaxSupply,
            ,
            ,
            ,
            address gotLendToken,
            address gotBorrowToken,
            ,
            ,
            ,
            uint256 gotThreshold
        ) = pool.poolBaseInfo(0);

        assertEq(gotSettleTime, settleTime);
        assertEq(gotEndTime, endTime);
        assertEq(gotMaxSupply, 1_000 ether);
        assertEq(gotLendToken, LEND_TOKEN);
        assertEq(gotBorrowToken, BORROW_TOKEN);
        assertEq(gotThreshold, 20_000_000);
    }

    /**
     * @notice Verify validCall-protected methods revert when multi-signature check fails.
     */
    function testValidCallRevertsWhenNotApproved() public {
        MockMultiSignatureReject msReject = new MockMultiSignatureReject();

        PledgePool rejectPool = new PledgePool(
            address(oracle),
            SWAP_ROUTER,
            payable(address(this)),
            address(msReject)
        );

        // Any validCall-protected function should fail under reject mock.
        vm.expectRevert(bytes("multiSignatureClient : This tx is not aprroved"));
        rejectPool.setMinAmount(1);
    }

    /**
     * @notice Verify ETH lend deposit updates user and pool accounting.
     * @dev This test uses lendToken = address(0), meaning ETH mode in getPayableAmount.
     */
    function testDepositLendWithEthUpdatesBalances() public {
        // Prepare one pool in MATCH state.
        pool.createPoolInfo(
            block.timestamp + 1 days,
            block.timestamp + 2 days,
            10_000,
            1_000 ether,
            150_000_000,
            LEND_TOKEN,
            BORROW_TOKEN,
            address(spToken),
            address(jpToken),
            20_000_000
        );

        // Reduce min amount so this test can use small ETH deposit.
        pool.setMinAmount(1 wei);

        address alice = address(0xA11CE);
        uint256 depositAmount = 2 ether;
        vm.deal(alice, 10 ether);

        // Alice deposits ETH into lend side.
        vm.prank(alice);
        pool.depositLend{value: depositAmount}(0, depositAmount);

        // Read user lend info from public mapping getter.
        (uint256 stakeAmount, uint256 refundAmount, bool hasNoRefund, bool hasNoClaim) = pool.userLendInfo(alice, 0);
        assertEq(stakeAmount, depositAmount);
        assertEq(refundAmount, 0);
        assertEq(hasNoRefund, false);
        assertEq(hasNoClaim, false);

        // Pool lendSupply should also increase by deposited ETH.
        (, , , , uint256 lendSupply, , , , , , , , ) = pool.poolBaseInfo(0);
        assertEq(lendSupply, depositAmount);
    }
}
