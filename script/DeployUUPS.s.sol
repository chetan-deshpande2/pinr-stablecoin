// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "../src/2-crypto/PINRCrypto.sol";
import "../src/2-crypto/VaultManager.sol";
import "../src/shared/PriceOracle.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract DeployUUPS is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerPrivateKey);

        // 1. Deploy Dependencies
        PINRCrypto pinr = new PINRCrypto();
        console.log("PINR Token deployed at:", address(pinr));

        PriceOracle oracle = new PriceOracle();
        console.log("Price Oracle deployed at:", address(oracle));

        // 2. Deploy Implementation
        VaultManager implementation = new VaultManager();
        console.log("VaultManager Implementation deployed at:", address(implementation));

        // 3. Encode Initialization Data
        bytes memory initData = abi.encodeCall(
            VaultManager.initialize,
            (address(pinr), address(oracle))
        );

        // 4. Deploy Proxy
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation),
            initData
        );
        console.log("VaultManager Proxy deployed at:", address(proxy));

        // 5. Setup: Set vault manager in PINR (must be the proxy address)
        pinr.setVaultManager(address(proxy));
        console.log("Vault Manager (Proxy) set in PINR");

        vm.stopBroadcast();
    }
}
