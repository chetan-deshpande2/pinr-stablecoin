# PINR Stablecoin

Crypto-collateralized stablecoin using CDP (Collateralized Debt Position) model. Built with Foundry.

## What is this?

PINR is a decentralized stablecoin backed by crypto assets like ETH and WBTC. Users lock collateral in vaults and mint PINR tokens against it. Similar to how MakerDAO works with DAI.

## Features

- Multi-collateral support (ETH, WBTC, etc)
- 150% minimum collateralization ratio
- Automated liquidations at 130% with 1-hour grace period
- 2% annual stability fee
- UUPS upgradeable pattern
- Emergency pause and withdrawal mechanisms
- Oracle price feeds with 2-day timelock for changes

## Quick Start

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation)
- Git

### Installation

```bash
git clone https://github.com/chetan-deshpande2/pinr-stablecoin.git
cd pinr-stablecoin
forge install
```

### Build

```bash
forge build
```

### Test

```bash
forge test
```

For detailed output:
```bash
forge test -vvv
```

For gas report:
```bash
forge test --gas-report
```

### Deploy Locally

Start local node:
```bash
anvil
```

In another terminal, deploy:
```bash
forge script script/DeployCryptoBacked.s.sol --rpc-url http://localhost:8545 --broadcast
```

## How it Works

1. **Open Vault**: Deposit collateral (e.g., 10 ETH worth $20,000)
2. **Borrow PINR**: Mint up to $13,333 PINR (150% collateralization)
3. **Manage Position**: Add collateral, borrow more, or repay debt
4. **Close Vault**: Repay all debt and withdraw collateral

If your collateral value drops below 130%, your vault can be liquidated after a 1-hour grace period.

## Project Structure

```
src/
├── 2-crypto/
│   ├── VaultManager.sol    # Main CDP logic
│   └── PINRCrypto.sol       # ERC20 stablecoin token
├── shared/
│   └── PriceOracle.sol      # Price feed oracle
test/
├── VaultManager.t.sol       # Main tests
└── VaultManagerUpgrade.t.sol # Upgrade tests
script/
└── DeployCryptoBacked.s.sol # Deployment script
```

## Key Contracts

### VaultManager
Main contract handling:
- Collateral management
- Vault operations (open, add, withdraw, borrow, repay, close)
- Liquidations
- Stability fees
- Admin functions

### PINRCrypto
ERC20 token with mint/burn restricted to VaultManager only.

## Testing

61 tests covering:
- Vault operations
- Liquidation mechanics
- Edge cases
- Access control
- Upgrades
- Fee accrual

All tests passing ✓

## Security

- Reentrancy protection on all state-changing functions
- Access control via OpenZeppelin Ownable
- Overflow protection (Solidity 0.8.22)
- Oracle manipulation prevention (2-day timelock)
- Front-running protection (liquidation grace period)
- Minimum thresholds to prevent dust attacks

**Note**: This is an educational/portfolio project. Not audited for production use.

## Configuration

Key parameters (in VaultManager.sol):
- `MIN_DEBT`: 100 PINR minimum
- `MIN_COLLATERAL_VALUE`: $150 minimum
- `LIQUIDATION_GRACE_PERIOD`: 1 hour
- `ORACLE_DELAY`: 2 days
- `MAX_STABILITY_FEE`: 10% annual

## Gas Optimization

The contract uses several gas optimization techniques:
- Packed storage structs
- Custom errors instead of require strings
- Unchecked math where safe
- Storage caching

## Deployment

For testnet/mainnet deployment, update the deployment script with:
- Your private key (use .env file)
- RPC URL
- Desired collateral parameters

Then run:
```bash
forge script script/DeployCryptoBacked.s.sol --rpc-url $RPC_URL --broadcast --verify
```

## License

MIT

## Disclaimer

This code is for educational purposes. Use at your own risk. Not audited.
