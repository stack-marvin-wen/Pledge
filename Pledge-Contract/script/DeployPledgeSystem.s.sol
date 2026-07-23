// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Script.sol";
import "forge-std/console2.sol";

import "../src/multiSignature/multiSignature.sol";
import "../src/pledge/BscPledgeOracle.sol";
import "../src/pledge/DebtToken.sol";
import "../src/pledge/PledgePool.sol";

/**
 * @title DeployPledgeSystem
 * @notice Deploys the core pledge protocol contracts in one run.
 * @dev Deployment order:
 * 1) multiSignature
 * 2) BscPledgeOracle
 * 3) DebtToken (spToken/jpToken)
 * 4) PledgePool
 * 5) Grant pool minter role on spToken/jpToken via multisig approvals
 */
contract DeployPledgeSystem is Script {
    struct DeployConfig {
        uint256 deployerPrivateKey;
        address swapRouter;
        address payable feeAddress;
        uint256 threshold;
        string spName;
        string spSymbol;
        string jpName;
        string jpSymbol;
    }

    struct DeployResult {
        address multiSig;
        address oracle;
        address spToken;
        address jpToken;
        address pledgePool;
    }

    /**
     * @notice Main entrypoint used by forge script.
     */
    function run() external returns (DeployResult memory result) {
        DeployConfig memory cfg = _readConfig();
        address deployer = vm.addr(cfg.deployerPrivateKey);

        vm.startBroadcast(cfg.deployerPrivateKey);

        // Step 1: Deploy multisig with deployer as the only owner by default.
        address[] memory owners = new address[](1);
        owners[0] = deployer;
        multiSignature ms = new multiSignature(owners, cfg.threshold);

        // Step 2: Deploy oracle and debt tokens that are governed by multisig.
        BscPledgeOracle oracle = new BscPledgeOracle(address(ms));
        DebtToken spToken = new DebtToken(cfg.spName, cfg.spSymbol, address(ms));
        DebtToken jpToken = new DebtToken(cfg.jpName, cfg.jpSymbol, address(ms));

        // Step 3: Deploy main pledge pool.
        PledgePool pool = new PledgePool(
            address(oracle),
            cfg.swapRouter,
            cfg.feeAddress,
            address(ms)
        );

        // Step 4: Grant pool permission to mint/burn sp/jp debt tokens.
        _approveAndCall(ms, address(spToken));
        spToken.addMinter(address(pool));

        _approveAndCall(ms, address(jpToken));
        jpToken.addMinter(address(pool));

        vm.stopBroadcast();

        result = DeployResult({
            multiSig: address(ms),
            oracle: address(oracle),
            spToken: address(spToken),
            jpToken: address(jpToken),
            pledgePool: address(pool)
        });

        _printResult(result);
    }

    /**
     * @notice Reads deployment parameters from environment variables.
     * @dev Required env:
     * - PRIVATE_KEY
     * - SWAP_ROUTER
     * Optional env:
     * - FEE_ADDRESS (defaults to deployer)
     * - MS_THRESHOLD (defaults to 1)
     * - SP_NAME/SP_SYMBOL/JP_NAME/JP_SYMBOL (have defaults)
     */
    function _readConfig() internal view returns (DeployConfig memory cfg) {
        cfg.deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        cfg.swapRouter = vm.envAddress("SWAP_ROUTER");

        address deployer = vm.addr(cfg.deployerPrivateKey);

        if (vm.envOr("FEE_ADDRESS_SET", false)) {
            cfg.feeAddress = payable(vm.envAddress("FEE_ADDRESS"));
        } else {
            cfg.feeAddress = payable(deployer);
        }

        cfg.threshold = vm.envOr("MS_THRESHOLD", uint256(1));
        cfg.spName = vm.envOr("SP_NAME", string("Stake Pledge Token"));
        cfg.spSymbol = vm.envOr("SP_SYMBOL", string("SPT"));
        cfg.jpName = vm.envOr("JP_NAME", string("Joint Pledge Token"));
        cfg.jpSymbol = vm.envOr("JP_SYMBOL", string("JPT"));
    }

    /**
     * @notice Creates + signs a multisig application for the target contract.
     * @dev This is required before calling validCall-protected functions.
     */
    function _approveAndCall(multiSignature ms, address target) internal {
        ms.createApplication(target);
        bytes32 appHash = ms.getApplicationHash(msg.sender, target);
        ms.signApplication(appHash);
    }

    /**
     * @notice Prints all deployed contract addresses.
     */
    function _printResult(DeployResult memory result) internal view {
        console2.log("=== Deployment Result ===");
        console2.log("multiSignature:", result.multiSig);
        console2.log("BscPledgeOracle:", result.oracle);
        console2.log("spToken:", result.spToken);
        console2.log("jpToken:", result.jpToken);
        console2.log("PledgePool:", result.pledgePool);
        console2.log("chainId:", block.chainid);
    }
}
