// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "./multiSignatureClient.sol";
library whiteListAddress{
    // 添加白名单地址temp
    function addWhiteListAddress(address[] storage whiteList,address temp)internal{
        if(!isEligibleAddress(whiteList,temp)){
            whiteList.push(temp);
        }
    } 
    // 白名单删除temp
    function removeWhiteListAddress(address[] storage whiteList,address temp) internal returns (bool){
        uint256 len = whiteList.length;
        uint256 i=0;
        for(;i<len;i++){
            if(whiteList[i] == temp){
                break;
            }
        }
        if(i < len){
            if(i!=len-1){
                whiteList[i] = whiteList[len-1];
            }
            whiteList.pop();
            return true;
        }
        return false;
    }
    // 检查temp是否在白名单中
    function isEligibleAddress(address[] storage whiteList,address temp) internal view returns (bool){
        uint256 len = whiteList.length;
        for (uint256 i=0;i<len;i++){
            if (whiteList[i] == temp)
                return true;
        }
        return false;
    }
}

contract multiSignature is multiSignatureClient { 
    uint256 private constant defaultIndex = 0;
    using whiteListAddress for address[];
    address[] public signatureOwners; // 多签管理员: 只有多签管理员可以修改多签管理员列表和阈值
    uint256 public threshold; // 多签阈值: 达到多少签名者同意，交易才生效
    struct signatureInfo{
        address applicant;
        address[] signatures;
    }
    mapping(bytes32 => signatureInfo[]) public signatureMap;

    /// @dev 事件: 转移多签管理员
    event TransferOwner(address indexed sender,address indexed oldOwner,address indexed newOwner);
    /// / @dev 事件: 创建多签申请
    event CreateApplication(address indexed from,address indexed to,bytes32 indexed msgHash);
    /// @dev 事件: 签名多签
    event SignApplication(address indexed from,bytes32 indexed msgHash,uint256 index);
    /// @dev 事件: 撤销签名
    event RevokeApplication(address indexed from,bytes32 indexed msgHash,uint256 index);

    modifier onlyOwner{
        require(signatureOwners.isEligibleAddress(msg.sender),"Multiple Signature : caller is not in the ownerList!");
        _;
    }
    modifier validIndex(bytes32 msghash,uint256 index){
        require(index<signatureMap[msghash].length,"Multiple Signature : Message index is overflow!");
        _;
    }
    /**
     * @notice 构造函数
     * @param owners 多签地址列表
     * @param limitedSignNum 签名数
     */
    constructor(address[] memory owners,uint256 limitedSignNum) multiSignatureClient(address(this)) {
        require(owners.length>=limitedSignNum,"Multiple Signature : Signature threshold is greater than owners' length!");
        signatureOwners = owners;
        threshold = limitedSignNum;
    }
    /**
     * @dev Owner转移
     * @param index 多签管理员索引
     * @param newOwner 新的多签管理员地址
     */
    function transferOwner(uint256 index,address newOwner) public onlyOwner validCall{
        require(index<signatureOwners.length,"Multiple Signature : Owner index is overflow!");
        emit TransferOwner(msg.sender,signatureOwners[index],newOwner);
        signatureOwners[index] = newOwner;
    }
    /**
     * @dev 创建应用
     * @param to 应用地址
     */
    function createApplication(address to) external returns(uint256) {
        bytes32 msgHash = keccak256(abi.encodePacked(msg.sender,to));
        uint256 index = signatureMap[msgHash].length;
        signatureMap[msgHash].push(signatureInfo(msg.sender,new address[](0)));
        emit CreateApplication(msg.sender,to,msgHash);
        return index;
    }
    /**
     * @dev 签名
     * @param msgHash 应用hash
     */
    function signApplication(bytes32 msgHash) external onlyOwner validIndex(msgHash,defaultIndex){
        emit SignApplication(msg.sender,msgHash,defaultIndex);
        signatureMap[msgHash][defaultIndex].signatures.addWhiteListAddress(msg.sender);
    }
    /**
     * @dev 撤销签名
     * @param msgHash 应用hash
     */
    function revokeApplication(bytes32 msgHash) external onlyOwner validIndex(msgHash,defaultIndex){
        emit RevokeApplication(msg.sender,msgHash,defaultIndex);
        signatureMap[msgHash][defaultIndex].signatures.removeWhiteListAddress(msg.sender);
    }
    /**
     * @dev 获取已允许的application
     * @param msghash 应用hash
     * @param lastIndex 上次处理后的索引
     */
    function getValidSignature(bytes32 msghash,uint256 lastIndex) external view returns(uint256){
        signatureInfo[] storage info = signatureMap[msghash];
        for (uint256 i=lastIndex;i<info.length;i++){
            if(info[i].signatures.length >= threshold){
                return i+1;
            }
        }
        return 0;
    }
    /**
     * @dev 获取application信息
     * @param msghash 应用hash
     * @param index 应用索引
     */
    function getApplicationInfo(bytes32 msghash,uint256 index) validIndex(msghash,index) public view returns (address,address[]memory) {
        signatureInfo memory info = signatureMap[msghash][index];
        return (info.applicant,info.signatures);
    }
    /**
     * @dev 获取多签的应用列表
     */
    function getApplicationCount(bytes32 msghash) public view returns (uint256) {
        return signatureMap[msghash].length;
    }
    /**
     * @dev 获取多签的应用hash
     * @param from 应用发起者
     * @param to 应用接收者
     */
    function getApplicationHash(address from,address to) public pure returns (bytes32) {
        return keccak256(abi.encodePacked(from, to));
    }
}