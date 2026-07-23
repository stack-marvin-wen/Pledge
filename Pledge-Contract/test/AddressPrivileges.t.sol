// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import "../src/pledge/AddressPrivileges.sol";
import "./mocks/MockMultiSig.t.sol";

/**
 * @title AddressPrivilegesTest
 * @notice Beginner-friendly tests for minter management and access control.
 */
contract AddressPrivilegesTest is Test {
    AddressPrivileges internal privileges;

    /**
     * @notice Deploy AddressPrivileges with an approve-style multi-signature mock.
     */
    function setUp() public {
        privileges = new AddressPrivileges(address(new MockMultiSigApprove()));
    }

    /**
     * @notice addMinter should store an address and make it queryable.
     */
    function testAddMinterStoresAddress() public {
        address minter = address(0x1001);

        bool added = privileges.addMinter(minter);

        assertTrue(added);
        assertTrue(privileges.isMinter(minter));
        assertEq(privileges.getMinterLength(), 1);
        assertEq(privileges.getMinter(0), minter);
    }

    /**
     * @notice addMinter should return false when adding a duplicate address.
     */
    function testAddMinterDuplicateReturnsFalse() public {
        address minter = address(0x1002);
        privileges.addMinter(minter);

        bool addedAgain = privileges.addMinter(minter);

        assertFalse(addedAgain);
        assertEq(privileges.getMinterLength(), 1);
    }

    /**
     * @notice delMinter should remove address from the set.
     */
    function testDelMinterRemovesAddress() public {
        address minter = address(0x1003);
        privileges.addMinter(minter);

        bool removed = privileges.delMinter(minter);

        assertTrue(removed);
        assertFalse(privileges.isMinter(minter));
        assertEq(privileges.getMinterLength(), 0);
    }

    /**
     * @notice validCall should revert when multi-signature validation rejects.
     */
    function testAddMinterRevertsWhenMultiSigRejects() public {
        AddressPrivileges rejectPrivileges = new AddressPrivileges(address(new MockMultiSigReject()));

        vm.expectRevert(bytes("multiSignatureClient : This tx is not aprroved"));
        rejectPrivileges.addMinter(address(0x1004));
    }
}
