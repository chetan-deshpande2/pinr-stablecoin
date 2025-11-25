// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/shared/PriceOracle.sol";
import "../src/mocks/MockERC20.sol";

contract PriceOracleTest is Test {
    PriceOracle public oracle;
    MockERC20 public weth;
    
    address public owner = address(this);
    
    function setUp() public {
        oracle = new PriceOracle();
        weth = new MockERC20("Wrapped ETH", "WETH", 18);
    }

    // ========== MANUAL PRICE TESTS ==========

    function testSetManualPrice() public {
        oracle.setManualPrice(address(weth), 2000 * 1e8);
        
        uint256 price = oracle.getPrice(address(weth));
        assertEq(price, 2000 * 1e8);
    }

    function testCannotSetZeroPrice() public {
        vm.expectRevert(PriceOracle.InvalidPrice.selector);
        oracle.setManualPrice(address(weth), 0);
    }

    function testCannotSetPriceForZeroAddress() public {
        vm.expectRevert(PriceOracle.InvalidAddress.selector);
        oracle.setManualPrice(address(0), 2000 * 1e8);
    }

    function testGetValueInUSD() public {
        oracle.setManualPrice(address(weth), 2000 * 1e8);
        
        uint256 value = oracle.getValueInUSD(address(weth), 10 ether, 18);
        assertEq(value, 20000 ether);  // 10 ETH * $2000 = $20,000
    }

    function testGetValueInUSDWithDifferentDecimals() public {
        MockERC20 wbtc = new MockERC20("Wrapped BTC", "WBTC", 8);
        oracle.setManualPrice(address(wbtc), 40000 * 1e8);
        
        uint256 value = oracle.getValueInUSD(address(wbtc), 1 * 1e8, 8);
        assertEq(value, 40000 ether);  // 1 BTC * $40,000 = $40,000
    }

    function testPriceNotSetReverts() public {
        vm.expectRevert(PriceOracle.PriceNotSet.selector);
        oracle.getPrice(address(weth));
    }

    function testToggleChainlink() public {
        oracle.setManualPrice(address(weth), 2000 * 1e8);
        
        // Initially using manual
        assertFalse(oracle.useChainlink(address(weth)));
        
        // Toggle to Chainlink (will fail without feed, but toggle works)
        oracle.toggleChainlink(address(weth), true);
        assertTrue(oracle.useChainlink(address(weth)));
        
        // Toggle back to manual
        oracle.toggleChainlink(address(weth), false);
        assertFalse(oracle.useChainlink(address(weth)));
    }

    function testIsPriceValid() public {
        // No price set
        assertFalse(oracle.isPriceValid(address(weth)));
        
        // Manual price set
        oracle.setManualPrice(address(weth), 2000 * 1e8);
        assertTrue(oracle.isPriceValid(address(weth)));
    }

    // ========== FUZZ TESTS ==========

    function testFuzzManualPrice(uint256 price) public {
        price = bound(price, 1, type(uint128).max);
        
        oracle.setManualPrice(address(weth), price);
        assertEq(oracle.getPrice(address(weth)), price);
    }

    function testFuzzValueInUSD(uint96 amount, uint96 price) public {
        amount = uint96(bound(amount, 1, 1000 ether));
        price = uint96(bound(price, 1 * 1e8, 100000 * 1e8));
        
        oracle.setManualPrice(address(weth), price);
        
        uint256 expectedValue = (uint256(amount) * price * 1e18) / 1e18 / 1e8;
        uint256 actualValue = oracle.getValueInUSD(address(weth), amount, 18);
        
        assertEq(actualValue, expectedValue);
    }
}
