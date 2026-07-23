// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/multiSignature/multiSignature.sol";

/**
 * @title MultiSignatureTest
 * @notice Beginner-friendly tests for basic multi-signature application flow.
 */
contract MultiSignatureTest is Test {
    multiSignature internal ms;
    address internal owner1 = address(0x4001);
    address internal owner2 = address(0x4002);

    /**
     * @notice Deploy multiSignature with threshold 1 for easier demonstration.
     */
    function setUp() public {
        address[] memory owners = new address[](2);
        owners[0] = owner1;
        owners[1] = owner2;

        ms = new multiSignature(owners, 1);
    }

    /**
     * @notice Owner creates an application, signs it, then signature becomes valid.
     */
    function testCreateAndSignApplication() public {
        // Application hash for (owner1 -> this contract address).
        bytes32 appHash = ms.getApplicationHash(owner1, address(this));

        // Owner1 creates the application entry at index 0.
        vm.prank(owner1);
        uint256 index = ms.createApplication(address(this));
        assertEq(index, 0);

        // Owner1 signs index 0; threshold is 1, so valid signature should pass.
        vm.prank(owner1);
        ms.signApplication(appHash);

        // getValidSignature returns index+1 when threshold is met.
        uint256 validIndexPlusOne = ms.getValidSignature(appHash, 0);
        assertEq(validIndexPlusOne, 1);
    }

    /**
     * @notice Non-owner accounts cannot sign applications.
     */
    function testNonOwnerCannotSign() public {
        address outsider = address(0x4999);
        bytes32 appHash = ms.getApplicationHash(owner1, address(this));

        vm.prank(owner1);
        ms.createApplication(address(this));

        vm.prank(outsider);
        vm.expectRevert(bytes("Multiple Signature : caller is not in the ownerList!"));
        ms.signApplication(appHash);
    }
}
