// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/2-crypto/VaultManager.sol";
import "../src/2-crypto/PINRCrypto.sol";
import "../src/shared/PriceOracle.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Utils.sol";

// Mock V2 contract for upgrade testing
contract VaultManagerV2 is VaultManager {
    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }
    
    function version() external pure returns (string memory) {
        return "V2";
    }
}

contract VaultManagerUpgradeTest is Test {
    VaultManager public implementation;
    ERC1967Proxy public proxy;
    VaultManager public vaultManager; // The proxy cast as VaultManager
    PINRCrypto public pinr;
    PriceOracle public oracle;

    address public owner = address(this);
    address public user = address(0x1);

    function setUp() public {
        // Deploy dependencies
        pinr = new PINRCrypto();
        oracle = new PriceOracle();

        // Deploy implementation
        implementation = new VaultManager();

        // Deploy proxy
        bytes memory initData = abi.encodeCall(
            VaultManager.initialize,
            (address(pinr), address(oracle))
        );
        proxy = new ERC1967Proxy(address(implementation), initData);
        
        // Cast proxy to VaultManager interface
        vaultManager = VaultManager(address(proxy));

        // Setup PINR
        pinr.setVaultManager(address(vaultManager));
    }

    function testInitialState() public {
        assertEq(address(vaultManager.PINR()), address(pinr));
        assertEq(address(vaultManager.oracle()), address(oracle));
        assertEq(vaultManager.owner(), owner);
    }

    function testUpgrade() public {
        // Deploy V2 implementation
        VaultManagerV2 implementationV2 = new VaultManagerV2();

        // Upgrade (use upgradeTo instead of upgradeToAndCall with empty data)
        vaultManager.upgradeTo(address(implementationV2));

        // Verify upgrade
        VaultManagerV2 vaultManagerV2 = VaultManagerV2(address(proxy));
        assertEq(vaultManagerV2.version(), "V2");

        // Verify state persistence
        assertEq(address(vaultManagerV2.PINR()), address(pinr));
        assertEq(address(vaultManagerV2.oracle()), address(oracle));
        assertEq(vaultManagerV2.owner(), owner);
    }

    function testCannotUpgradeUnauthorized() public {
        VaultManagerV2 implementationV2 = new VaultManagerV2();

        vm.prank(user);
        vm.expectRevert("Ownable: caller is not the owner");
        vaultManager.upgradeToAndCall(address(implementationV2), "");
    }
}
