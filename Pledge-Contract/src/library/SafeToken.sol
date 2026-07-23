// SPDX-License-Identifier: MIT

pragma solidity ^0.8.30;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";

library SafeToken { 
    function myBalance(address token) internal view returns (uint256) {
        return IERC20(token).balanceOf(address(this));
    }
    function balanceOf(address token,address user) internal view returns(uint256){
        return IERC20(token).balanceOf(user);
    }
    /**
    问： 为什么不使用IERC20(token).approve(to,value) 而是使用token.call(abi.encodeWithSelector(0x095ea7b3, to, value))?
    答： 因为有些代币的approve函数没有返回值，使用IERC20(token).approve(to,value)会导致调用失败，而使用token.call(abi.encodeWithSelector(0x095ea7b3, to, value))可以兼容所有代币
     */
    function safeApprove(address token, address to, uint256 value) internal{
        (bool success, bytes memory data) = token.call(abi.encodeWithSelector(0x095ea7b3, to, value));
        require(success && (data.length == 0 || abi.decode(data, (bool))), "!safeApprove");
    }
    function safeTransfer(address token, address to, uint256 value) internal{
        (bool success, bytes memory data) = token.call(abi.encodeWithSelector(0xa9059cbb, to, value));
        require(success && (data.length == 0 || abi.decode(data, (bool))), "!safeTransfer");
    }
    function safeTransferFrom(address token, address from, address to, uint256 value) internal{
        (bool success, bytes memory data) = token.call(abi.encodeWithSelector(0x23b872dd, from, to, value));
        require(success && (data.length == 0 || abi.decode(data, (bool))), "!safeTransferFrom");
    }
}