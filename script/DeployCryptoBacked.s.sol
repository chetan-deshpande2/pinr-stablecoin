// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "../src/PINRCoin.sol";
import "../src/VaultManager.sol";
import "../src/shared/PriceOracle.sol";
import "../src/mocks/MockERC20.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/**
 * @title DeployPINR
 * @notice Final deployment script for production-ready PINR stablecoin
 */
contract DeployPINR is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy PINR token
        PINRCoin pinr = new PINRCoin();
        console.log("PINR Token deployed at:", address(pinr));

        // 2. Deploy Price Oracle (with Chainlink support)
        PriceOracle oracle = new PriceOracle();
        console.log("Price Oracle deployed at:", address(oracle));

        // 3. Deploy Vault Manager (UUPS Proxy)
        VaultManager implementation = new VaultManager();
        console.log(
            "VaultManager Implementation deployed at:",
            address(implementation)
        );

        bytes memory initData = abi.encodeCall(
            VaultManager.initialize,
            (address(pinr), address(oracle))
        );
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation),
            initData
        );
        VaultManager vaultManager = VaultManager(address(proxy));
        console.log("VaultManager Proxy deployed at:", address(vaultManager));

        // 4. Setup: Set vault manager in PINR
        pinr.setVaultManager(address(vaultManager));
        console.log("Vault Manager set in PINR");

        // 5. Deploy mock collateral tokens for testing
        MockERC20 weth = new MockERC20("Wrapped ETH", "WETH", 18);
        MockERC20 wbtc = new MockERC20("Wrapped BTC", "WBTC", 8);
        console.log("WETH deployed at:", address(weth));
        console.log("WBTC deployed at:", address(wbtc));

        // 6. Setup prices
        oracle.setManualPrice(address(weth), 2000 * 1e8); // $2000/ETH
        oracle.setManualPrice(address(wbtc), 40000 * 1e8); // $40000/BTC
        console.log("Prices set: ETH=$2000, BTC=$40000");

        // 7. Enable collaterals
        vaultManager.enableCollateral(
            address(weth),
            15000, // 150% min ratio
            13000, // 130% liquidation ratio
            1000, // 10% penalty
            18, // decimals
            1000000 ether // $1M debt ceiling
        );
        console.log("WETH enabled as collateral");

        vaultManager.enableCollateral(
            address(wbtc),
            14000, // 140% min ratio (less risky)
            12000, // 120% liquidation ratio
            800, // 8% penalty
            8, // decimals
            500000 ether // $500k debt ceiling
        );
        console.log("WBTC enabled as collateral");

        // 8. Mint some test tokens to deployer
        weth.mint(msg.sender, 100 ether);
        wbtc.mint(msg.sender, 5 * 1e8); // 5 BTC
        console.log("Minted test tokens to deployer");

        vm.stopBroadcast();

        console.log("\n=== Deployment Complete ===");
        console.log("PINR Token:", address(pinr));
        console.log("Vault Manager:", address(vaultManager));
        console.log("Price Oracle:", address(oracle));
        console.log("WETH:", address(weth));
        console.log("WBTC:", address(wbtc));
        console.log("\nCollaterals enabled: WETH, WBTC");
        console.log("Ready for multi-collateral vault operations!");
    }
}
