// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import "../library/SafeTransfer.sol";
import "../interface/IDebtToken.sol";
import "../interface/IBscPledgeOracle.sol";
import "../interface/IUniswapV2Router02.sol";
import "../multiSignature/multiSignatureClient.sol";

contract PledgePool is ReentrancyGuard, SafeTransfer, multiSignatureClient{
    using SafeMath for uint256;
    using SafeERC20 for IERC20;
    uint256 constant internal calDecimal = 1e18;

    uint256 constant internal baseDecimal = 1e8;
    uint256 public minAmount = 100e18;

    uint256 constant baseYear = 365 days;

    enum PoolState{
        MATCH,
        EXECUTION,
        FINISH,
        LIQUIDATION,
        UNDONE
    }
    PoolState constant defaultState = PoolState.MATCH;

    bool public globalPaused = false;
    // pancake 交换网络router
    address public swapRouter;

    address payable public feeAddress;

    // oracle address
    IBscPledgeOracle public oracle;
    // 借贷手续费
    uint256 public lendFee; // 借出
    uint256 public borrowFee; // 借入

    // 抵押池基本信息

    struct PoolBaseInfo{
        uint256 settleTime; // 结算时间
        uint256 endTime; // 结束时间
        uint256 interestRate; // 固定利率, 单位为1e8
        uint256 maxSupply; // 池的最大限额
        uint256 lendSupply; // 可借出额度
        uint256 borrowSupply; // 可借入额度
        uint256 martgageRate; // 抵押率, 单位为1e8
        address lendToken; // 存入代币
        address borrowToken; // 借出代币
        PoolState state; // 池状态
        IDebtToken spCoin;          // sp_token的erc20地址 (比如 spBUSD_1..)
        IDebtToken jpCoin;          // jp_token的erc20地址 (比如 jpBTC_1..)
        uint256 autoLiquidateThreshold; // 自动清算阈值 (触发清算阈值)
    }

    PoolBaseInfo[] public poolBaseInfo; // 池信息

    struct PoolDataInfo{
        uint256 settleAmountLend; // 结算时实际出借金额（出借人） settleAmountLend 表示结算时真正被拿去参与撮合、进入最终结算的那部分
        uint256 settleAmountBorrow; // 结算时实际借出金额
        uint256 finishAmountLend; // 完成时实际出借金额
        uint256 finishAmountBorrow; // 完成时实际借出金额
        uint256 liquidationAmounLend; // 清算时实际出借金额
        uint256 liquidationAmountBorrow; // 清算时实际借出金额
    }

    PoolDataInfo[] public poolDataInfo;

    struct BorrowInfo{
        uint256 stakeAmount; // 当前借款的质押金额
        uint256 refundAmount; // 多余的退款金额
        bool hasNoRefund; // 默认为false，false=未退款 true=已退款
        bool hasNoClaim; // 默认为false，false=未领取 true=已领取
    }
    // 用户address:池子ID:借款信息
    mapping(address => mapping(uint256 => BorrowInfo)) public userBorrowInfo; // 用户借款信息
    struct LendInfo{
        uint256 stakeAmount; // 当前质押金额
        uint256 refundAmount; // 多余的退款金额
        bool hasNoRefund; // 默认为false，false=未退款 true=已退款
        bool hasNoClaim; // 默认为false，false=未领取 true=已领取
    }

    // 用户address:池子ID:借出信息
    mapping(address => mapping(uint256 => LendInfo)) public userLendInfo; // 用户借款信息

    // 存款借出事件，from是借出者地址，token是借出的代币地址，amount是借出的数量，mintAmount是生成的数量
    event DepositLend(address indexed from,address indexed token,uint256 amount,uint256 mintAmount); 
    // 借出退款事件，from是退款者地址，token是退款的代币地址，refund是退款的数量
    event RefundLend(address indexed from, address indexed token, uint256 refund); 
    // 借出索赔事件，from是索赔者地址，token是索赔的代币地址，amount是索赔的数量
    event ClaimLend(address indexed from, address indexed token, uint256 amount); 
    // 提取借出事件，from是提取者地址，token是提取的代币地址，amount是提取的数量，burnAmount是销毁的数量
    event WithdrawLend(address indexed from,address indexed token,uint256 amount,uint256 burnAmount);
    // 存款借入事件，from是借入者地址，token是借入的代币地址，amount是借入的数量，mintAmount是生成的数量
    event DepositBorrow(address indexed from,address indexed token,uint256 amount,uint256 mintAmount); 
    // 借入退款事件，from是退款者地址，token是退款的代币地址，refund是退款的数量
    event RefundBorrow(address indexed from, address indexed token, uint256 refund);
    // 借入索赔事件，from是索赔者地址，token是索赔的代币地址，amount是索赔的数量
    event ClaimBorrow(address indexed from, address indexed token, uint256 amount); 
    // 提取借入事件，from是提取者地址，token是提取的代币地址，amount是提取的数量，burnAmount是销毁的数量
    event WithdrawBorrow(address indexed from,address indexed token,uint256 amount,uint256 burnAmount); 
    // 交换事件，fromCoin是交换前的币种地址，toCoin是交换后的币种地址，fromValue是交换前的数量，toValue是交换后的数量
    event Swap(address indexed fromCoin,address indexed toCoin,uint256 fromValue,uint256 toValue); 
    // 紧急借入提取事件，from是提取者地址，token是提取的代币地址，amount是提取的数量
    event EmergencyBorrowWithdrawal(address indexed from, address indexed token, uint256 amount); 
     // 紧急借出提取事件，from是提取者地址，token是提取的代币地址，amount是提取的数量
    event EmergencyLendWithdrawal(address indexed from, address indexed token, uint256 amount);
    // 状态改变事件，pid是项目id，beforeState是改变前的状态，afterState是改变后的状态
    event StateChange(uint256 indexed pid, uint256 indexed beforeState, uint256 indexed afterState); 
     // 设置费用事件，newLendFee是新的借出费用，newBorrowFee是新的借入费用
    event SetFee(uint256 indexed newLendFee, uint256 indexed newBorrowFee);
    // 设置交换路由器地址事件，oldSwapAddress是旧的交换地址，newSwapAddress是新的交换地址
    event SetSwapRouterAddress(address indexed oldSwapAddress, address indexed newSwapAddress); 
     // 设置费用地址事件，oldFeeAddress是旧的费用地址，newFeeAddress是新的费用地址
    event SetFeeAddress(address indexed oldFeeAddress, address indexed newFeeAddress);
    // 设置最小数量事件，oldMinAmount是旧的最小数量，newMinAmount是新的最小数量
    event SetMinAmount(uint256 indexed oldMinAmount, uint256 indexed newMinAmount); 

    constructor(address _oracle,address _swapRouter,address payable _feeAddress,address _multiSignature) multiSignatureClient(_multiSignature){
        require(_oracle != address(0),"PledgePool : oracle address is zero!");
        require(_swapRouter != address(0),"PledgePool : swapRouter address is zero!");
        require(_feeAddress != address(0),"PledgePool : feeAddress address is zero!");
        oracle = IBscPledgeOracle(_oracle);
        swapRouter = _swapRouter;
        feeAddress = _feeAddress;
        lendFee = 0;
        borrowFee = 0;
    }
    /**
     * @dev 设置手续费
     * @param _lendFee 借币手续费
     * @param _borrowFee 取回手续费
     * validCall 验证当前调用者针对当前合约地址的这次操作，是否已通过多签审批。
     */
    function setFee(uint256 _lendFee,uint256 _borrowFee) validCall external{
        lendFee = _lendFee;
        borrowFee = _borrowFee;
        emit SetFee(_lendFee,_borrowFee);
    }
    /**
     * @dev 设置swapRouter地址
     * @param _swapRouter swapRouter地址
     */
    function setSwapRouterAddress(address _swapRouter) validCall external{
        require(_swapRouter != address(0), "Is zero address");
        emit SetSwapRouterAddress(swapRouter,_swapRouter);
        swapRouter = _swapRouter;
    }
    /**
     * @dev 设置手续费地址
     * @param _feeAddress 手续费地址
     */
    function setFeeAddress(address payable _feeAddress) validCall external{
        require(_feeAddress != address(0), "Is zero address");
        emit SetFeeAddress(feeAddress,_feeAddress);
        feeAddress = _feeAddress;
    }
    /**
     * @dev 设置最小兑换数量
     * @param _minAmount 最小兑换数量
     */
    function setMinAmount(uint256 _minAmount) validCall external{
        emit SetMinAmount(minAmount,_minAmount);
        minAmount = _minAmount;
    }
    /**
     * @dev 获取池子长度
     * @return 池子长度
     */
    function poolLength() external view returns (uint256) {
        return poolBaseInfo.length;
    }
    /**
     * @dev 创建池子信息
     * @param _settleTime 结算时间
     * @param _endTime 结算结束时间
     * @param _interestRate 借币利率
     * @param _maxSupply 最大供应量
     * @param _martgageRate 抵押率
     * @param _lendToken 借币代币
     * @param _borrowToken 取回代币
     * @param _spToken 质押代币
     * @param _jpToken 质押代币
     * @param _autoLiquidateThreshold 自动清算阈值

     */
    function createPoolInfo(
        uint256 _settleTime, 
        uint256 _endTime, 
        uint64 _interestRate, 
        uint256 _maxSupply, 
        uint256 _martgageRate,
        address _lendToken,
        address _borrowToken,
        address _spToken,
        address _jpToken,
        uint256 _autoLiquidateThreshold
    )public validCall{
        // 需要结束时间大于结算时间
        require(_endTime > _settleTime, "createPool:end time grate than settle time");
        // 需要_jpToken不是零地址
        require(_jpToken != address(0), "createPool:is zero address");
        // 需要_spToken不是零地址
        require(_spToken != address(0), "createPool:is zero address");
        // 推入基础池信息
        poolBaseInfo.push(PoolBaseInfo({
            settleTime: _settleTime,
            endTime: _endTime,
            interestRate: _interestRate,
            maxSupply: _maxSupply,
            lendSupply:0,
            borrowSupply:0,
            martgageRate: _martgageRate,
            lendToken:_lendToken,
            borrowToken:_borrowToken,
            state: defaultState,
            spCoin: IDebtToken(_spToken),
            jpCoin: IDebtToken(_jpToken),
            autoLiquidateThreshold:_autoLiquidateThreshold
        }));
        // 推入池数据信息
        poolDataInfo.push(PoolDataInfo({
            settleAmountLend:0,
            settleAmountBorrow:0,
            finishAmountLend:0,
            finishAmountBorrow:0,
            liquidationAmounLend:0,
            liquidationAmountBorrow:0
        }));
    }
    /**
     * @dev 获取池子状态
     * @param _pid 池子id
     * @return 池子状态
     */
    function getPoolState(uint256 _pid) view external returns (uint256){
        return uint256(poolBaseInfo[_pid].state);
    }

    /**
     * @dev 质押代币
     * @param _pid 池子id
     * @param _stakeAmount 质押数量
     */
    function depositLend(uint256 _pid,uint256 _stakeAmount) external payable nonReentrant notPause timeBefore(_pid) stateMatch(_pid){
        
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        LendInfo storage lendInfo = userLendInfo[msg.sender][_pid];

        // 需要满足现在池子最大质押量-池子目前提供的质押量 >= 当前需要质押的量
        require(_stakeAmount <= (pool.maxSupply).sub(pool.lendSupply), unicode"depositLend: 数量超过限制");

        uint256 amount = getPayableAmount(pool.lendToken,_stakeAmount);
        require(amount > minAmount, unicode"depositLend: 少于最小金额");
        lendInfo.hasNoClaim = false;
        lendInfo.hasNoRefund = false;
        if(pool.lendToken == address(0)){
            lendInfo.stakeAmount = lendInfo.stakeAmount.add(msg.value);
            pool.lendSupply = pool.lendSupply.add(msg.value);
        }else{
            lendInfo.stakeAmount = lendInfo.stakeAmount.add(_stakeAmount);
            pool.lendSupply = pool.lendSupply.add(_stakeAmount);
        }
        emit DepositLend(msg.sender,pool.lendToken,_stakeAmount,amount);
    }

    /**
     * @dev 退还过量存款给存款人
     * @param _pid 池子ID
     */
    function refundLend(uint256 _pid) external nonReentrant notPause timeAfter(_pid) stateNotMatchUndone(_pid){ 
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        PoolDataInfo storage data = poolDataInfo[_pid];

        LendInfo storage lendInfo=userLendInfo[msg.sender][_pid];

        require(lendInfo.stakeAmount > 0, "refundLend: not pledged"); // 需要用户已经质押了一定数量
        require(pool.lendSupply.sub(data.settleAmountLend) > 0, "refundLend: not refund"); // 需要池中还有未退还的金额
        require(!lendInfo.hasNoRefund, "refundLend: repeat refund"); // 需要用户没有重复退款

        // 用户份额 = 当前质押金额 / 总金额
        uint256 userShare = lendInfo.stakeAmount.mul(calDecimal).div(pool.lendSupply);
        // refundAmount = 总退款金额 * 用户份额
        uint256 refundAmount = (pool.lendSupply.sub(data.settleAmountLend)).mul(userShare).div(calDecimal); // data.settleAmountLend 表示结算时真正被拿去参与撮合、进入最终结算的那部分
        // 退款操作
        _redeem(payable(msg.sender),pool.lendToken,refundAmount);

        lendInfo.hasNoRefund = true;
        lendInfo.refundAmount = lendInfo.refundAmount.add(refundAmount);

        emit RefundLend(msg.sender, pool.lendToken, refundAmount); // 触发退款事件
    }
    /**
     * @dev 领取借款奖励(也叫做质押挖矿)
     * @param _pid 池子ID
     */
    function claimLend(uint256 _pid) external nonReentrant notPause timeAfter(_pid) stateNotMatchUndone(_pid){ 
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        PoolDataInfo storage data = poolDataInfo[_pid];

        LendInfo storage lendInfo=userLendInfo[msg.sender][_pid];
        // 金额限制
        require(lendInfo.stakeAmount > 0, unicode"claimLend: 不能领取 sp_token"); // 需要用户的质押金额大于0
        require(!lendInfo.hasNoClaim, unicode"claimLend: 不能再次领取"); // 用户不能再次领取
        // 用户份额 = 当前质押金额 / 总金额
        uint256 userShare = lendInfo.stakeAmount.mul(calDecimal).div(pool.lendSupply);
        // totalSpAmount = settleAmountLend
        uint256 totalSpAmount = data.settleAmountLend; // 总的Sp金额等于借款结算金额

        // 用户 sp 金额 = totalSpAmount * 用户份额
        uint256 spAmount = totalSpAmount.mul(userShare).div(calDecimal); 
        // 铸造 sp token
        pool.spCoin.mint(msg.sender, spAmount);
        // 更新领取标志
        lendInfo.hasNoClaim = true;  
        emit ClaimLend(msg.sender, pool.borrowToken, spAmount); // 触发领取借款事件
    }

    /**
     * @dev 提取借款
     * @param _pid 池子ID
     * @param _spAmount sp_token数量
     */
    function withdrawLend(uint256 _pid, uint256 _spAmount) external nonReentrant notPause stateFinishLiquidation(_pid){ 
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        PoolDataInfo storage data = poolDataInfo[_pid];
        require(_spAmount > 0, unicode"withdrawLend: 取款金额为零");
        // 销毁 sp_token
        pool.spCoin.burn(msg.sender,_spAmount);
        // 计算销毁份额
        uint256 totalSpAmount = data.settleAmountLend;
        // sp份额 = _spAmount/totalSpAmount
        uint256 spShare = _spAmount.mul(calDecimal).div(totalSpAmount);
        // 完成
        if (pool.state == PoolState.FINISH) {
            // forge-lint: disable-next-line(block-timestamp)
            require(block.timestamp > pool.endTime, unicode"withdrawLend: 少于结束时间");
            // 赎回金额 = finishAmountLend * sp份额
            uint256 redeemAmount = data.finishAmountLend.mul(spShare).div(calDecimal);
            _redeem(payable(msg.sender),pool.lendToken,redeemAmount);
            emit WithdrawLend(msg.sender,pool.lendToken,redeemAmount,_spAmount);
        }
        if (pool.state == PoolState.LIQUIDATION) {
            // forge-lint: disable-next-line(block-timestamp)
            require(block.timestamp > pool.settleTime, unicode"withdrawLend: 少于匹配时间");
            // 赎回金额
            uint256 redeemAmount = data.liquidationAmounLend.mul(spShare).div(calDecimal);
            // 退款动作
             _redeem(payable(msg.sender),pool.lendToken,redeemAmount);
             emit WithdrawLend(msg.sender,pool.lendToken,redeemAmount,_spAmount);
        }
    }
    /**
     * @dev 紧急借款提款(风险：它并不会再区分这笔钱是否已经参与了借贷撮合。
     * 只要状态被切到 UNDONE，就会按“用户记录的质押额”去提，不看 settleAmountLend/borrow 情况。)
     * 如果实际上资金已经被借出、合约里余额不够，_redeem 会因为转账失败而 revert（提不出来）。
     * 这段函数还存在账务一致性风险：提完后没有同步减少 pool.lendSupply，也没把 lendInfo.stakeAmount 清零，
     * 只是把 hasNoRefund 置为 true。
     * @param _pid 池子ID
     */
    function emergencyLendWithdrawal(uint256 _pid) external nonReentrant notPause stateUndone(_pid){
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        require(pool.lendSupply > 0,"emergencLend: not withdrawal"); // 要求贷款供应大于0
        // 贷款紧急提款
        LendInfo storage lendInfo = userLendInfo[msg.sender][_pid]; // 获取用户的贷款信息
        // 限制金额
        require(lendInfo.stakeAmount > 0, "refundLend: not pledged"); // 要求质押金额大于0
        require(!lendInfo.hasNoRefund, "refundLend: again refund"); // 要求没有退款
        // 退款操作
        _redeem(payable(msg.sender),pool.lendToken,lendInfo.stakeAmount); // 执行赎回操作
        // 更新用户信息
        lendInfo.hasNoRefund = true; // 设置没有退款为真
        emit EmergencyLendWithdrawal(msg.sender, pool.lendToken, lendInfo.stakeAmount); // 触发紧急贷款提款事件
    }
    /**
     * @dev 借款质押
     * @param _pid 池子ID
     * @param _stakeAmount 质押数量
     */
    function depositBorrow(uint256 _pid, uint256 _stakeAmount) external payable nonReentrant notPause timeBefore(_pid) stateMatch(_pid){

        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        BorrowInfo storage borrowInfo = userBorrowInfo[msg.sender][_pid];

        uint256 amount = getPayableAmount(pool.borrowToken,_stakeAmount);
        require(amount > 0, 'depositBorrow: deposit amount is zero'); // 要求质押金额大于0

        borrowInfo.hasNoClaim = false;
        borrowInfo.hasNoRefund = false;

        if(pool.borrowToken == address(0)){
            borrowInfo.stakeAmount =  borrowInfo.stakeAmount.add(msg.value);
            pool.borrowSupply = pool.borrowSupply.add(msg.value);
        }else{
            borrowInfo.stakeAmount =  borrowInfo.stakeAmount.add(_stakeAmount);
            pool.borrowSupply = pool.borrowSupply.add(_stakeAmount);
        }
        emit DepositBorrow(msg.sender, pool.borrowToken, _stakeAmount, amount); // 触发质押借款事件
    }
    /**
     * @dev 提取借款质押
     * @param _pid 池子id
     */
    function refundBorrow(uint256 _pid) external nonReentrant notPause timeAfter(_pid) stateNotMatchUndone(_pid){
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        BorrowInfo storage borrowInfo = userBorrowInfo[msg.sender][_pid];
        PoolDataInfo storage data = poolDataInfo[_pid];

        require(pool.borrowSupply.sub(data.settleAmountBorrow) > 0, "refundBorrow: not refund"); // 需要借款供应量减去结算借款量大于0
        require(borrowInfo.stakeAmount > 0, "refundBorrow: not pledged"); // 需要借款人的质押量大于0
        require(!borrowInfo.hasNoRefund, "refundBorrow: again refund"); // 需要借款人没有退款

        uint256 userShare = borrowInfo.stakeAmount.mul(calDecimal).div(pool.borrowSupply); // 用户份额 = 借款人质押量 / 借款供应量

        uint256 refundAmount = (pool.borrowSupply.sub(data.settleAmountBorrow)).mul(userShare).div(calDecimal); // 退款金额 = (借款供应量 - 结算借款量) * 用户份额

        _redeem(payable(msg.sender),pool.borrowToken,refundAmount); // 执行赎回操作

        borrowInfo.refundAmount = borrowInfo.refundAmount.add(refundAmount); // 更新借款人的退款金额
        borrowInfo.hasNoRefund = true; // 设置借款人已经退款
        emit RefundBorrow(msg.sender, pool.borrowToken, refundAmount); // 触发退款事件
    }
    /**
     * @dev 领取借款奖励(也叫做质押挖矿)
     * @param _pid 池子ID
     */
    function claimBorrow(uint256 _pid) external nonReentrant notPause timeAfter(_pid) stateNotMatchUndone(_pid){
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        BorrowInfo storage borrowInfo = userBorrowInfo[msg.sender][_pid];
        PoolDataInfo storage data = poolDataInfo[_pid];

        require(borrowInfo.stakeAmount > 0, "claimBorrow: not pledged"); // 需要借款人的质押量大于0
        require(!borrowInfo.hasNoClaim, "claimBorrow: again claim"); // 需要借款人没有领取

        uint256 userShare = borrowInfo.stakeAmount.mul(calDecimal).div(pool.borrowSupply); // 用户份额 = 借款人质押量 / 借款供应量

        uint256 totalJpAmount = data.settleAmountBorrow; // 总的JP金额等于结算借款量

        uint256 jpAmount = totalJpAmount.mul(userShare).div(calDecimal); // 借款人JP金额 = 总的JP金额 * 用户份额

        pool.jpCoin.mint(msg.sender, jpAmount); // 铸造JP代币给借款人

        borrowInfo.hasNoClaim = true; // 设置借款人已经领取
        emit ClaimBorrow(msg.sender, pool.borrowToken, jpAmount); // 触发领取事件
    }

    function withdrawBorrow(uint256 _pid,uint256 _jpAmount) external nonReentrant notPause stateFinishLiquidation(_pid){
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        PoolDataInfo storage data = poolDataInfo[_pid];
        // 要求提取的金额大于0
        require(_jpAmount > 0, 'withdrawBorrow: withdraw amount is zero');

        pool.jpCoin.burn(msg.sender,_jpAmount); // 销毁JP代币

        uint256 totalJpAmount = data.settleAmountBorrow.mul(pool.martgageRate).div(baseDecimal); // 总的JP金额等于结算借款量
        uint256 jqShare = _jpAmount.mul(calDecimal).div(totalJpAmount); // JP份额 = 提取的JP金额 / 总的JP金额

        if(pool.state == PoolState.FINISH){
            // 要求当前时间大于结束时间
            // forge-lint: disable-next-line(block-timestamp)
            require(block.timestamp > pool.endTime, "withdrawBorrow: less than end time");
            uint256 redeemAmount = jqShare.mul(data.finishAmountBorrow).div(calDecimal);
            _redeem(payable(msg.sender), pool.borrowToken, redeemAmount);
            emit WithdrawBorrow(msg.sender, pool.borrowToken, _jpAmount, redeemAmount);
        }
        if(pool.state == PoolState.LIQUIDATION){
            // 要求当前时间大于结算时间
            // forge-lint: disable-next-line(block-timestamp)
            require(block.timestamp > pool.settleTime, "withdrawBorrow: less than settle time");
            uint256 redeemAmount = jqShare.mul(data.liquidationAmountBorrow).div(calDecimal);
            _redeem(payable(msg.sender), pool.borrowToken, redeemAmount);
            emit WithdrawBorrow(msg.sender, pool.borrowToken, _jpAmount, redeemAmount);
        }
    }
    /**
     * @dev 紧急借款提款(风险：它并不会再区分这笔钱是否已经参与了借贷撮合。
     * 只要状态被切到 UNDONE，就会按“用户记录的质押额”去提，不看 settleAmountLend/borrow 情况。)
     * 如果实际上资金已经被借出、合约里余额不够，_redeem 会因为转出失败而失败。
     */
    function emergencyBorrowWithdrawal(uint256 _pid) external nonReentrant notPause stateUndone(_pid) {
        // 获取池子的基本信息
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        // 确保借款供应大于0
        require(pool.borrowSupply > 0,"emergencyBorrow: not withdrawal");
        // 获取借款者的借款信息
        BorrowInfo storage borrowInfo = userBorrowInfo[msg.sender][_pid];
        // 确保借款者的质押金额大于0
        require(borrowInfo.stakeAmount > 0, "refundBorrow: not pledged");
        // 确保借款者没有进行过退款
        require(!borrowInfo.hasNoRefund, "refundBorrow: again refund");
        // 执行赎回操作
        _redeem(payable(msg.sender),pool.borrowToken,borrowInfo.stakeAmount);
        // 标记借款者已经退款
        borrowInfo.hasNoRefund = true;
        // 触发紧急借款提取事件
        emit EmergencyBorrowWithdrawal(msg.sender, pool.borrowToken, borrowInfo.stakeAmount);
    }

    /**
     * @dev 检查是否可以结算
     * @param _pid 池子ID
     * @return 是否可以结算
     */
    function checkoutSettle(uint256 _pid) public view returns(bool){
        // forge-lint: disable-next-line(block-timestamp)
        return block.timestamp > poolBaseInfo[_pid].settleTime;
    }
    /**
     * @dev 结算
     * @param _pid 池子ID
     */
    function settle(uint256 _pid) public validCall{
        // 获取基础池信息
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        // 获取数据池信息
        PoolDataInfo storage data = poolDataInfo[_pid];
        // 需要当前时间大于池子的结算时间
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp > poolBaseInfo[_pid].settleTime, unicode"settle: 小于结算时间");
        // 池子的状态必须是匹配状态
        require(pool.state == PoolState.MATCH, unicode"settle: 池子状态必须是匹配");

        if(pool.lendSupply > 0 && pool.borrowSupply > 0){
            // 计算标的物价格
            uint256[2] memory prices= getUnderlyingPriceView(_pid);
            // 总保证金价值 = 保证金数量 * 保证金价格
            uint256 totalValue = pool.borrowSupply.mul(prices[1].mul(calDecimal)).div(prices[0]).div(calDecimal); // 计算总价值
            // 转换为稳定币价值
            uint256 actualValue = totalValue.mul(baseDecimal).div(pool.martgageRate);
            if (pool.lendSupply > actualValue) {
                // 总借款大于总借出
                data.settleAmountLend = actualValue;
                data.settleAmountBorrow = pool.borrowSupply;
            }else {
                // 总借款小于总借出
                data.settleAmountLend = pool.lendSupply;
                data.settleAmountBorrow = pool.lendSupply.mul(pool.martgageRate).div(prices[1].mul(baseDecimal).div(prices[0]));
            }
            // 更新池子状态
            pool.state = PoolState.EXECUTION;
            // 触发事件
            emit StateChange(_pid,uint256(PoolState.MATCH), uint256(PoolState.EXECUTION));
        } else {
            // 极端情况，借款或借出任一为0
            pool.state = PoolState.UNDONE;
            data.settleAmountLend = pool.lendSupply;
            data.settleAmountBorrow = pool.borrowSupply;
            emit StateChange(_pid,uint256(PoolState.MATCH), uint256(PoolState.UNDONE));
        }
    }
    /**
     * @dev 检查是否可以完成
     * @param _pid 池子ID
     * @return 是否可以完成
     */
    function checkoutFinish(uint256 _pid) public view returns(bool){
        // forge-lint: disable-next-line(block-timestamp)
        return block.timestamp > poolBaseInfo[_pid].endTime;
    }
    /**
     * @dev 完成
     * @param _pid 池子ID
     */
    function finish(uint256 _pid) public validCall{
        // 获取基础池子信息和数据信息
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        PoolDataInfo storage data = poolDataInfo[_pid];
        // 验证当前时间是否大于池子的结束时间
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp > poolBaseInfo[_pid].endTime, "finish: less than end time");
        // 验证池子的状态是否为执行状态
        require(pool.state == PoolState.EXECUTION,"finish: pool state must be execution");
        // 获取借款和贷款的token
        (address token0, address token1) = (pool.borrowToken, pool.lendToken);
        // 计算时间比率 = ((结束时间 - 结算时间) * 基础小数)/365天
        uint256 timeRatio = ((pool.endTime.sub(pool.settleTime)).mul(baseDecimal)).div(baseYear);
        // 计算利息 = 时间比率 * 利率 * 结算贷款金额
        uint256 interest = timeRatio.mul(pool.interestRate.mul(data.settleAmountLend)).div(1e16);
        // 计算贷款金额 = 结算贷款金额 + 利息
        uint256 lendAmount = data.settleAmountLend.add(interest);
        // 计算销售金额 = 贷款金额*(1+贷款费)
        uint256 sellAmount = lendAmount.mul(lendFee.add(baseDecimal)).div(baseDecimal);
        // 执行交换操作
        (uint256 amountSell,uint256 amountIn) = _sellExactAmount(swapRouter,token0,token1,sellAmount);
        // 验证交换后的金额是否大于等于贷款金额
        require(amountIn >= lendAmount, "finish: Slippage is too high");
        // 如果交换后的金额大于贷款金额，计算费用并赎回
        if (amountIn > lendAmount) {
            uint256 feeAmount = amountIn.sub(lendAmount) ;
            // 贷款费
            _redeem(feeAddress,pool.lendToken, feeAmount);
            data.finishAmountLend = amountIn.sub(feeAmount);
        }else {
            data.finishAmountLend = amountIn;
        }
        // 计算剩余的借款金额并赎回借款费
        uint256 remianNowAmount = data.settleAmountBorrow.sub(amountSell);
        uint256 remianBorrowAmount = redeemFees(borrowFee,pool.borrowToken,remianNowAmount);
        data.finishAmountBorrow = remianBorrowAmount;

        // 更新池子状态为完成
        pool.state = PoolState.FINISH;

        // 触发状态改变事件
        emit StateChange(_pid,uint256(PoolState.EXECUTION), uint256(PoolState.FINISH));
    }
    /**
     * @dev 检查是否可以清算
     * @param _pid 池子ID
     * @return 是否可以清算
     */
    function checkoutLiquidate(uint256 _pid) external view returns(bool) {
        PoolBaseInfo storage pool = poolBaseInfo[_pid]; // 获取基础池信息
        PoolDataInfo storage data = poolDataInfo[_pid]; // 获取池数据信息
        // 保证金价格
        uint256[2]memory prices = getUnderlyingPriceView(_pid); // 获取标的价格视图
        // 保证金当前价值 = 保证金数量 * 保证金价格
        uint256 borrowValueNow = data.settleAmountBorrow.mul(prices[1].mul(calDecimal).div(prices[0])).div(calDecimal);
        // 清算阈值 = settleAmountLend*(1+autoLiquidateThreshold)
        uint256 valueThreshold = data.settleAmountLend.mul(baseDecimal.add(pool.autoLiquidateThreshold)).div(baseDecimal);
        return borrowValueNow < valueThreshold; // 如果保证金当前价值小于清算阈值，则返回true，否则返回false
    }
    /**
     * @dev 清算
     * @param _pid 池id
     */
    function liquidate(uint256 _pid) public validCall {
        PoolDataInfo storage data = poolDataInfo[_pid]; // 获取池子的数据信息
        PoolBaseInfo storage pool = poolBaseInfo[_pid]; // 获取池子的基本信息
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp > pool.settleTime, unicode"现在的时间小于匹配时间"); // 需要当前时间大于结算时间
        require(pool.state == PoolState.EXECUTION, unicode"liquidate: 池子的状态必须是执行状态"); // 需要池子的状态是执行状态
        // sellamount
        (address token0, address token1) = (pool.borrowToken, pool.lendToken); // 获取借款和贷款的token
        // 时间比率 = ((结束时间 - 结算时间) * 基础小数)/365天
        uint256 timeRatio = ((pool.endTime.sub(pool.settleTime)).mul(baseDecimal)).div(baseYear);
        // 利息 = 时间比率 * 利率 * 结算贷款金额
        uint256 interest = timeRatio.mul(pool.interestRate.mul(data.settleAmountLend)).div(1e16);
        // 贷款金额 = 结算贷款金额 + 利息
        uint256 lendAmount = data.settleAmountLend.add(interest);
        // sellamount = lendAmount*(1+lendFee)
        // 添加贷款费用
        uint256 sellAmount = lendAmount.mul(lendFee.add(baseDecimal)).div(baseDecimal);
        (uint256 amountSell,uint256 amountIn) = _sellExactAmount(swapRouter,token0,token1,sellAmount); // 卖出准确的金额
        // 可能会有滑点，amountIn - lendAmount < 0;
        if (amountIn > lendAmount) {
            uint256 feeAmount = amountIn.sub(lendAmount) ; // 费用金额
            // 贷款费用
            _redeem(feeAddress,pool.lendToken, feeAmount);
            data.liquidationAmounLend = amountIn.sub(feeAmount);
        }else {
            data.liquidationAmounLend = amountIn;
        }
        // liquidationAmountBorrow  借款费用
        uint256 remianNowAmount = data.settleAmountBorrow.sub(amountSell); // 剩余的现在的金额
        uint256 remianBorrowAmount = redeemFees(borrowFee,pool.borrowToken,remianNowAmount); // 剩余的借款金额
        data.liquidationAmountBorrow = remianBorrowAmount;
        // 更新池子状态
        pool.state = PoolState.LIQUIDATION;
         // 事件
        emit StateChange(_pid,uint256(PoolState.EXECUTION), uint256(PoolState.LIQUIDATION));
    }
    /**
     * @dev 赎回费用
     * @param feeRatio 费用比例
     * @param token 代币地址
     * @param amount 金额
     * @return 实际赎回的金额
     */
    function redeemFees(uint256 feeRatio,address token,uint256 amount) internal returns (uint256){
        // 计算费用，费用 = 金额 * 费率 / 基数
        uint256 fee = amount.mul(feeRatio)/baseDecimal;
        // 如果费用大于0
        if (fee>0){
            // 从费用地址赎回相应的费用
            _redeem(feeAddress,token, fee);
        }
        // 返回金额减去费用
        return amount.sub(fee);
    }

    
    /**
     @dev 获取为了拿到 amountOut 需要输入多少 token0
     @param _swapRouter 交换路由器地址
     @param token0 输入代币地址
     @param token1 输出代币地址
     @param amountOut 输出代币数量
     @return 输入代币数量
     */
    function _getAmountIn(address _swapRouter,address token0,address token1,uint256 amountOut) internal view returns (uint256){
        IUniswapV2Router02 IUniswap = IUniswapV2Router02(_swapRouter);
        address[] memory path = _getSwapPath(swapRouter,token0,token1);
        uint[] memory amounts = IUniswap.getAmountsIn(amountOut, path);
        return amounts[0];
    } 

    /**
     * @dev 卖出精确数量的代币
     * 1. 先算要卖多少（amountSell）
     * amountout > 0 时调用 _getAmountIn(...) 计算为了拿到 amountout 需要输入多少 token0
     * amountout == 0 时直接 amountSell = 0
     * 2. 再执行兑换
     * 调用 _swap(_swapRouter, token0, token1, amountSell)
     * 3. 返回两个值
     * 第一个返回值：amountSell（实际卖出的 token0）
     * 第二个返回值：_swap(...) 的结果（通常是实际换回的 token1）
     */
    function _sellExactAmount(address _swapRouter,address token0,address token1,uint256 amountout) internal returns (uint256,uint256){
        uint256 amountSell = amountout > 0 ? _getAmountIn(swapRouter,token0,token1,amountout) : 0;
        return (amountSell,_swap(_swapRouter,token0,token1,amountSell));
    }
    /**
     * @dev 从swapRouter 卖出 token0，并返回实际换回的 token1
     * @param _swapRouter swapRouter
     * @param token0 token0
     * @param token1 token1
     * @param amountout token1的输出数量
     * @return 实际换回的 token1 数量
     */
    function _swap(address _swapRouter,address token0,address token1,uint256 amountout) internal returns (uint256){
        if (token0 != address(0)){
            _safeApprove(token0, address(_swapRouter), type(uint256).max);
        }
        if (token1 != address(0)){
            _safeApprove(token1, address(_swapRouter), type(uint256).max);
        }
        IUniswapV2Router02 IUniswap = IUniswapV2Router02(_swapRouter);
        address[] memory path = _getSwapPath(_swapRouter,token0,token1);
        uint256[] memory amounts;
        if(token0 == address(0)){
            amounts = IUniswap.swapExactETHForTokens{value:amountout}(0, path,address(this), block.timestamp + 30);
        }else if(token1 == address(0)){
            amounts = IUniswap.swapExactTokensForETH(amountout,0, path, address(this), block.timestamp + 30);
        }else{
            amounts = IUniswap.swapExactTokensForTokens(amountout,0, path, address(this), block.timestamp + 30);
        }
        emit Swap(token0,token1,amounts[0],amounts[amounts.length-1]);
        return amounts[amounts.length-1];
    } 
    /**
     * @dev 获取swap的输出路径
     * @param _swapRouter swapRouter地址
     * @param token0 swap的输入代币
     * @param token1 swap的输出代币
     * @return path swap的输出路径
     */
    function _getSwapPath(address _swapRouter,address token0,address token1) internal pure returns (address[] memory path){
        IUniswapV2Router02 IUniswap = IUniswapV2Router02(_swapRouter);
        path = new address[](2);
        path[0] = token0 == address(0) ? IUniswap.WETH() : token0;
        path[1] = token1 == address(0) ? IUniswap.WETH() : token1;
    }
    /**
     * @dev 批量授权
     * @param token 代币
     * @param to 授权地址
     * @param value 授权数量
     */
    function _safeApprove(address token, address to, uint256 value) internal {
        (bool success, bytes memory data) = token.call(abi.encodeWithSelector(0x095ea7b3, to, value));
        require(success && (data.length == 0 || abi.decode(data, (bool))), "!safeApprove");
    }
    /**
     * @dev 获取标的价格
     */
    function getUnderlyingPriceView(uint256 _pid) public view returns (uint256[2] memory){
        PoolBaseInfo storage pool = poolBaseInfo[_pid];
        uint256[] memory assets = new uint256[](2);
        assets[0] = uint256(uint160(pool.lendToken));
        assets[1] = uint256(uint160(pool.borrowToken));

        uint256[] memory prices = oracle.getPrices(assets);

        return [prices[0],prices[1]];
    }
    modifier timeBefore(uint256 _pid){
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp < poolBaseInfo[_pid].endTime, "Less than this time");
        _;
    }
    modifier timeAfter(uint256 _pid){
        // forge-lint: disable-next-line(block-timestamp)
        require(block.timestamp >= poolBaseInfo[_pid].endTime, "Greater than this time");
        _;
    }

    modifier stateMatch(uint256 _pid){
        require(poolBaseInfo[_pid].state == PoolState.MATCH, "state: Pool status is not equal to match");
        _;
    }
    modifier stateNotMatchUndone(uint256 _pid){
        require(
            poolBaseInfo[_pid].state == PoolState.EXECUTION || 
            poolBaseInfo[_pid].state == PoolState.FINISH || 
            poolBaseInfo[_pid].state == PoolState.LIQUIDATION, 
            "state: not match and undone"
        );
        _;
    }
    modifier stateFinishLiquidation(uint256 _pid){
        require(
            poolBaseInfo[_pid].state == PoolState.FINISH || 
            poolBaseInfo[_pid].state == PoolState.LIQUIDATION,
            "state: finish liquidation");
        _;
    }
    modifier notPause(){
        require(globalPaused == false, "Stake has been suspended");
        _;
    }

    modifier stateUndone(uint256 _pid){
        require(poolBaseInfo[_pid].state == PoolState.UNDONE,"state: state must be undone");
        _;
    }
}