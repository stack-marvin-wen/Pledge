# Pledge Protocol Deployment (Foundry)

This guide shows how to deploy the full protocol using:

- `script/DeployPledgeSystem.s.sol`

## 1) Required Environment Variables

```bash
export PRIVATE_KEY=<your_deployer_private_key>
export SWAP_ROUTER=<router_address>
```

## 2) Optional Environment Variables

```bash
# Use this switch if you want to provide a custom fee address
export FEE_ADDRESS_SET=true
export FEE_ADDRESS=<fee_collector_address>

# Multisig threshold (default = 1)
export MS_THRESHOLD=1

# Debt token names/symbols
export SP_NAME="Stake Pledge Token"
export SP_SYMBOL="SPT"
export JP_NAME="Joint Pledge Token"
export JP_SYMBOL="JPT"
```

If `FEE_ADDRESS_SET` is not set to `true`, the deployer address will be used as `feeAddress`.

## 3) Deploy to Anvil (Local)

```bash
anvil
```

In another terminal:

```bash
forge script script/DeployPledgeSystem.s.sol:DeployPledgeSystem \
  --rpc-url http://127.0.0.1:8545 \
  --broadcast
```

## 4) Deploy to Testnet/Mainnet

```bash
forge script script/DeployPledgeSystem.s.sol:DeployPledgeSystem \
  --rpc-url <your_rpc_url> \
  --broadcast \
  --verify
```

> Remove `--verify` if you do not want source verification.

## 5) What the Script Deploys

1. `multiSignature` (deployer as owner)
2. `BscPledgeOracle`
3. `DebtToken` for `spToken`
4. `DebtToken` for `jpToken`
5. `PledgePool`
6. Grants `PledgePool` minter role on both debt tokens

## 6) Notes

- The script auto-handles `validCall`-protected calls by creating and signing multisig applications before calling `addMinter`.
- For production, you likely want to replace single-owner multisig setup with a real owners list and threshold > 1.
