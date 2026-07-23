// SPDX-License-Identifier: MIT

pragma solidity ^0.8.30;

import "./SafeErc20.sol";

contract SafeTransfer {
    using SafeERC20 for IERC20;

    event Redeem(address indexed recieptor,address indexed token,uint256 amount);

    function getPayableAmount(address token,uint256 amount) internal returns(uint256) {
        if(token == address(0)){
            amount = msg.value;
        }else if(amount > 0){
            IERC20(token).safeTransferFrom(msg.sender,address(this),amount);
        }
        return amount;
    }

    function _redeem(address payable recieptor, address token, uint256 amount) internal{
        if(token==address(0)){
            recieptor.transfer(amount);
        }else{
            IERC20(token).safeTransfer(recieptor,amount);
        }
        emit Redeem(recieptor,token,amount);
    }
}