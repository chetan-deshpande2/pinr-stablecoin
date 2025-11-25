// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title PINRCrypto
 * @notice PINR Stablecoin - Crypto-Collateralized (CDP Model)
 * @dev Only the VaultManager can mint and burn tokens
 */
contract PINRCrypto is ERC20, Ownable {
    address public vaultManager;

    event VaultManagerSet(address indexed vaultManager);

    modifier onlyVaultManager() {
        require(msg.sender == vaultManager, "PINRCrypto: Only VaultManager");
        _;
    }

    constructor() ERC20("PINR Crypto", "PINR") Ownable(msg.sender) {}

    /**
     * @notice Set the vault manager address
     * @param _vaultManager The address of the VaultManager contract
     */
    function setVaultManager(address _vaultManager) external onlyOwner {
        require(_vaultManager != address(0), "PINRCrypto: Invalid address");
        vaultManager = _vaultManager;
        emit VaultManagerSet(_vaultManager);
    }

    /**
     * @notice Mint new PINR tokens
     * @param to The address to mint to
     * @param amount The amount to mint
     */
    function mint(address to, uint256 amount) external onlyVaultManager {
        _mint(to, amount);
    }

    /**
     * @notice Burn PINR tokens
     * @param from The address to burn from
     * @param amount The amount to burn
     */
    function burn(address from, uint256 amount) external onlyVaultManager {
        _burn(from, amount);
    }
}
