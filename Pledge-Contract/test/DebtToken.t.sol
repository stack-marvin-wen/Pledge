// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/pledge/DebtToken.sol";
import "./mocks/MockMultiSig.t.sol";

/**
 * @title DebtTokenTest
 * @notice Beginner-friendly tests for minter-gated mint/burn behavior.
 */
contract DebtTokenTest is Test {
    DebtToken internal token;

    /**
     * @notice Deploy DebtToken with approve-style multi-signature mock.
     */
    function setUp() public {
        token = new DebtToken("Debt Token", "DEBT", address(new MockMultiSigApprove()));
    }

    /**
     * @notice A configured minter can mint and burn tokens.
     */
    function testMinterCanMintAndBurn() public {
        address minter = address(0x3001);
        address user = address(0x3002);

        // Add minter through AddressPrivileges layer.
        token.addMinter(minter);

        // Mint as minter.
        vm.prank(minter);
        bool minted = token.mint(user, 100 ether);
        assertTrue(minted);
        assertEq(token.balanceOf(user), 100 ether);
        assertEq(token.totalSupply(), 100 ether);

        // Burn as minter.
        vm.prank(minter);
        bool burned = token.burn(user, 40 ether);
        assertTrue(burned);
        assertEq(token.balanceOf(user), 60 ether);
        assertEq(token.totalSupply(), 60 ether);
    }

    /**
     * @notice Non-minter accounts must not mint.
     */
    function testNonMinterCannotMint() public {
        address attacker = address(0x3003);

        vm.prank(attacker);
        vm.expectRevert(bytes("Token: caller is not the minter"));
        token.mint(attacker, 1 ether);
    }
}
