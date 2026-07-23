// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

/**
 * @title MockMultiSigApprove
 * @notice Test double: always approves multi-signature validation.
 */
contract MockMultiSigApprove {
    function getValidSignature(bytes32, uint256) external pure returns (uint256) {
        return 1;
    }
}

/**
 * @title MockMultiSigReject
 * @notice Test double: always rejects multi-signature validation.
 */
contract MockMultiSigReject {
    function getValidSignature(bytes32, uint256) external pure returns (uint256) {
        return 0;
    }
}
