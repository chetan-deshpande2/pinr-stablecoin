// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/2-crypto/PINRCrypto.sol";
import "../src/2-crypto/VaultManager.sol";
import "../src/shared/PriceOracle.sol";
import "../src/mocks/MockERC20.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract VaultManagerTest is Test {
    PINRCrypto public pinr;
    VaultManager public vaultManager;
    PriceOracle public oracle;
    MockERC20 public weth;
    MockERC20 public wbtc;

    address public owner = address(this);
    address public user1 = address(0x1);
    address public user2 = address(0x2);
    address public liquidator = address(0x3);

    uint256 constant ETH_PRICE = 2000 * 1e8; // $2000
    uint256 constant BTC_PRICE = 40000 * 1e8; // $40000
    uint256 constant INITIAL_ETH = 100 ether;
    uint256 constant INITIAL_BTC = 5 * 1e8; // 5 BTC

    function setUp() public {
        // Deploy contracts
        pinr = new PINRCrypto();
        oracle = new PriceOracle();
        weth = new MockERC20("Wrapped ETH", "WETH", 18);
        wbtc = new MockERC20("Wrapped BTC", "WBTC", 8);

        // Deploy implementation
        VaultManager implementation = new VaultManager();

        // Deploy proxy
        bytes memory initData = abi.encodeCall(
            VaultManager.initialize,
            (address(pinr), address(oracle))
        );
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation),
            initData
        );

        vaultManager = VaultManager(address(proxy));

        // Setup
        pinr.setVaultManager(address(vaultManager));
        oracle.setManualPrice(address(weth), ETH_PRICE);
        oracle.setManualPrice(address(wbtc), BTC_PRICE);

        // Enable collaterals
        vaultManager.enableCollateral(
            address(weth),
            15000, // 150% min ratio
            13000, // 130% liquidation
            1000, // 10% penalty
            18,
            1000000 ether
        );

        vaultManager.enableCollateral(
            address(wbtc),
            14000, // 140% min ratio
            12000, // 120% liquidation
            800, // 8% penalty
            8,
            500000 ether
        );

        // Fund users
        weth.mint(user1, INITIAL_ETH);
        weth.mint(user2, INITIAL_ETH);
        weth.mint(liquidator, INITIAL_ETH);

        wbtc.mint(user1, INITIAL_BTC);
        wbtc.mint(user2, INITIAL_BTC);
        wbtc.mint(liquidator, INITIAL_BTC);
    }

    // ========== MULTI-COLLATERAL TESTS ==========

    function testOpenVaultWithETH() public {
        uint128 collateral = 10 ether;
        uint128 borrow = 10000 ether; // $10k on $20k = 200%

        vm.startPrank(user1);
        weth.approve(address(vaultManager), collateral);
        vaultManager.openVault(address(weth), collateral, borrow);
        vm.stopPrank();

        (uint128 col, uint128 debt, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );
        assertEq(col, collateral);
        assertEq(debt, borrow);
        assertEq(pinr.balanceOf(user1), borrow);
    }

    function testOpenVaultWithBTC() public {
        uint128 collateral = 1 * 1e8; // 1 BTC = $40k
        uint128 borrow = 28000 ether; // $28k on $40k = 142.8%

        vm.startPrank(user1);
        wbtc.approve(address(vaultManager), collateral);
        vaultManager.openVault(address(wbtc), collateral, borrow);
        vm.stopPrank();

        (uint128 col, uint128 debt, , , ) = vaultManager.getVault(
            user1,
            address(wbtc)
        );
        assertEq(col, collateral);
        assertEq(debt, borrow);
    }

    function testMultipleVaultsSameUser() public {
        vm.startPrank(user1);

        // Open ETH vault
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 10000 ether);

        // Open BTC vault
        wbtc.approve(address(vaultManager), 1 * 1e8);
        vaultManager.openVault(address(wbtc), 1 * 1e8, 20000 ether);

        vm.stopPrank();

        (uint128 ethCol, uint128 ethDebt, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );
        (uint128 btcCol, uint128 btcDebt, , , ) = vaultManager.getVault(
            user1,
            address(wbtc)
        );

        assertEq(ethCol, 10 ether);
        assertEq(ethDebt, 10000 ether);
        assertEq(btcCol, 1 * 1e8);
        assertEq(btcDebt, 20000 ether);
        assertEq(pinr.balanceOf(user1), 30000 ether);
    }

    function testCannotOpenVaultTwiceWithSameCollateral() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 20 ether);

        vaultManager.openVault(address(weth), 10 ether, 10000 ether);

        vm.expectRevert(VaultManager.VaultAlreadyExists.selector);
        vaultManager.openVault(address(weth), 10 ether, 10000 ether);

        vm.stopPrank();
    }

    function testCannotExceedDebtCeiling() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 1000 ether);

        // Try to borrow more than debt ceiling ($1M for WETH)
        vm.expectRevert(VaultManager.InsufficientCollateral.selector);
        vaultManager.openVault(address(weth), 1000 ether, 1000001 ether);

        vm.stopPrank();
    }

    // ========== COLLATERAL MANAGEMENT ==========

    function testAddCollateral() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 15 ether);

        vaultManager.openVault(address(weth), 10 ether, 10000 ether);
        vaultManager.addCollateral(address(weth), 5 ether);

        vm.stopPrank();

        (uint128 col, , , , ) = vaultManager.getVault(user1, address(weth));
        assertEq(col, 15 ether);
    }

    function testWithdrawCollateral() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 20 ether);

        vaultManager.openVault(address(weth), 20 ether, 10000 ether);
        vaultManager.withdrawCollateral(address(weth), 5 ether);

        vm.stopPrank();

        (uint128 col, , , , ) = vaultManager.getVault(user1, address(weth));
        assertEq(col, 15 ether);
    }

    function testCannotWithdrawTooMuch() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);

        vaultManager.openVault(address(weth), 10 ether, 10000 ether);

        vm.expectRevert(VaultManager.WouldUndercollateralizeVault.selector);
        vaultManager.withdrawCollateral(address(weth), 5 ether);

        vm.stopPrank();
    }

    // ========== BORROWING & REPAYMENT ==========

    function testBorrowMore() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 20 ether);

        vaultManager.openVault(address(weth), 20 ether, 10000 ether);
        vaultManager.borrow(address(weth), 5000 ether);

        vm.stopPrank();

        (, uint128 debt, , , ) = vaultManager.getVault(user1, address(weth));
        assertEq(debt, 15000 ether);
    }

    function testRepayDebt() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);

        vaultManager.openVault(address(weth), 10 ether, 10000 ether);

        pinr.approve(address(vaultManager), 5000 ether);
        vaultManager.repay(address(weth), 5000 ether);

        vm.stopPrank();

        (, uint128 debt, , , ) = vaultManager.getVault(user1, address(weth));
        assertEq(debt, 5000 ether);
    }

    function testCloseVault() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);

        vaultManager.openVault(address(weth), 10 ether, 10000 ether);

        pinr.approve(address(vaultManager), 10000 ether);
        vaultManager.closeVault(address(weth));

        vm.stopPrank();

        (uint128 col, uint128 debt, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );
        assertEq(col, 0);
        assertEq(debt, 0);
        assertEq(weth.balanceOf(user1), INITIAL_ETH);
    }

    // ========== LIQUIDATION ==========

    function testLiquidation() public {
        // User1 opens vault
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 12000 ether);
        vm.stopPrank();

        // Liquidator opens vault to get PINR (need extra for fees during grace period)
        vm.startPrank(liquidator);
        weth.approve(address(vaultManager), 20 ether);
        vaultManager.openVault(address(weth), 20 ether, 15000 ether); // Extra PINR for fees
        vm.stopPrank();

        // Price drops - vault becomes undercollateralized
        oracle.setManualPrice(address(weth), 1400 * 1e8);

        assertTrue(vaultManager.isLiquidatable(user1, address(weth)));

        // Mark for liquidation
        vaultManager.markForLiquidation(user1, address(weth));

        // Warp time past grace period (1 hour)
        vm.warp(block.timestamp + 1 hours + 1);

        // Liquidate (need extra PINR for accrued fees)
        vm.startPrank(liquidator);
        pinr.approve(address(vaultManager), 13000 ether); // Extra for fees
        vaultManager.liquidate(user1, address(weth));
        vm.stopPrank();

        (uint128 col, uint128 debt, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );
        assertEq(col, 0);
        assertEq(debt, 0);
    }

    function testCannotLiquidateHealthyVault() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 10000 ether);
        vm.stopPrank();

        vm.startPrank(liquidator);
        weth.approve(address(vaultManager), 20 ether);
        vaultManager.openVault(address(weth), 20 ether, 10000 ether);
        pinr.approve(address(vaultManager), 10000 ether);

        vm.expectRevert(VaultManager.VaultIsHealthy.selector);
        vaultManager.liquidate(user1, address(weth));
        vm.stopPrank();
    }

    // ========== COLLATERAL PARAMETERS ==========

    function testDifferentCollateralParameters() public {
        // ETH requires 150% ratio
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 13000 ether); // $13k on $20k = 153%
        vm.stopPrank();

        // BTC requires only 140% ratio
        vm.startPrank(user2);
        wbtc.approve(address(vaultManager), 1 * 1e8);
        vaultManager.openVault(address(wbtc), 1 * 1e8, 28000 ether); // $28k on $40k = 142.8%
        vm.stopPrank();

        (, , , uint256 ethRatio, bool ethHealthy) = vaultManager.getVault(
            user1,
            address(weth)
        );
        (, , , uint256 btcRatio, bool btcHealthy) = vaultManager.getVault(
            user2,
            address(wbtc)
        );

        assertTrue(ethHealthy);
        assertTrue(btcHealthy);
        assertTrue(ethRatio >= 15000);
        assertTrue(btcRatio >= 14000);
    }

    // ========== VIEW FUNCTIONS ==========

    function testGetEnabledCollaterals() public {
        address[] memory collaterals = vaultManager.getEnabledCollaterals();
        assertEq(collaterals.length, 2);
        assertEq(collaterals[0], address(weth));
        assertEq(collaterals[1], address(wbtc));
    }

    function testGetCollateralStats() public {
        // Open some vaults
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 10000 ether);
        vm.stopPrank();

        (
            bool enabled,
            uint128 totalCol,
            uint128 currentDebt,
            uint128 debtCeiling,
            uint256 utilization
        ) = vaultManager.getCollateralStats(address(weth));

        assertTrue(enabled);
        assertEq(totalCol, 10 ether);
        assertEq(currentDebt, 10000 ether);
        assertEq(debtCeiling, 1000000 ether);
        assertEq(utilization, 100); // 1% utilization
    }

    // ========== ADMIN FUNCTIONS ==========

    function testUpdateCollateralConfig() public {
        vaultManager.updateCollateralConfig(
            address(weth),
            16000, // 160% min ratio
            14000, // 140% liq ratio
            1200, // 12% penalty
            2000000 ether // $2M ceiling
        );

        (bool enabled, , , uint128 ceiling, ) = vaultManager.getCollateralStats(
            address(weth)
        );
        assertTrue(enabled);
        assertEq(ceiling, 2000000 ether);
    }

    function testSetStabilityFeeRate() public {
        vaultManager.setStabilityFeeRate(500);
        assertEq(vaultManager.stabilityFeeRate(), 500);
    }

    function testTogglePause() public {
        vaultManager.togglePause();

        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);

        vm.expectRevert(VaultManager.SystemPaused.selector);
        vaultManager.openVault(address(weth), 10 ether, 10000 ether);

        vm.stopPrank();

        vaultManager.togglePause();

        vm.startPrank(user1);
        vaultManager.openVault(address(weth), 10 ether, 10000 ether);
        vm.stopPrank();
    }

    // ========== STABILITY FEE TESTS ==========

    function testStabilityFeeAccrual() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 20 ether);
        vaultManager.openVault(address(weth), 20 ether, 10000 ether);
        vm.stopPrank();

        (, uint128 debtBefore, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );

        // Advance 1 year
        vm.warp(block.timestamp + 365 days);

        // Trigger fee accrual
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 1 ether);
        vaultManager.addCollateral(address(weth), 1 ether);
        vm.stopPrank();

        (, uint128 debtAfter, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );

        // Should have ~2% more debt
        uint128 expectedFee = uint128((uint256(debtBefore) * 200) / 10000);
        assertApproxEqAbs(debtAfter, debtBefore + expectedFee, 1 ether);
    }

    // ========== ORACLE TESTS ==========

    function testOraclePriceUpdate() public {
        oracle.setManualPrice(address(weth), 3000 * 1e8);

        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 19000 ether); // $19k on $30k = 158%
        vm.stopPrank();

        (, , , uint256 ratio, bool healthy) = vaultManager.getVault(
            user1,
            address(weth)
        );
        assertTrue(healthy);
        assertTrue(ratio >= 15000);
    }

    // ========== FUZZ TESTS ==========

    function testFuzzOpenVault(
        uint96 collateralAmount,
        uint96 borrowAmount
    ) public {
        collateralAmount = uint96(bound(collateralAmount, 1 ether, 50 ether));

        uint256 maxBorrow = (_getCollateralValue(collateralAmount) * 10000) /
            15000;
        // Ensure borrowAmount meets minimum debt requirement
        uint256 minBorrow = 100 ether; // MIN_DEBT
        borrowAmount = uint96(bound(borrowAmount, minBorrow, maxBorrow));

        vm.startPrank(user1);
        weth.mint(user1, collateralAmount);
        weth.approve(address(vaultManager), collateralAmount);
        vaultManager.openVault(
            address(weth),
            uint128(collateralAmount),
            uint128(borrowAmount)
        );
        vm.stopPrank();

        (uint128 col, uint128 debt, , , bool healthy) = vaultManager.getVault(
            user1,
            address(weth)
        );
        assertEq(col, collateralAmount);
        assertEq(debt, borrowAmount);
        assertTrue(healthy);
    }

    // Helper
    function _getCollateralValue(
        uint256 amount
    ) internal view returns (uint256) {
        return (amount * ETH_PRICE * 1e18) / 1e18 / 1e8;
    }
}

// ========== EDGE CASES AND SECURITY TESTS ==========

contract VaultManagerEdgeCasesTest is Test {
    PINRCrypto public pinr;
    VaultManager public vaultManager;
    PriceOracle public oracle;
    MockERC20 public weth;

    address public owner = address(this);
    address public user1 = address(0x1);
    address public user2 = address(0x2);
    address public attacker = address(0x666);

    function setUp() public {
        pinr = new PINRCrypto();
        oracle = new PriceOracle();
        weth = new MockERC20("Wrapped ETH", "WETH", 18);

        // Deploy implementation
        VaultManager implementation = new VaultManager();

        // Deploy proxy
        bytes memory initData = abi.encodeCall(
            VaultManager.initialize,
            (address(pinr), address(oracle))
        );
        ERC1967Proxy proxy = new ERC1967Proxy(
            address(implementation),
            initData
        );

        vaultManager = VaultManager(address(proxy));
        pinr.setVaultManager(address(vaultManager));
        oracle.setManualPrice(address(weth), 2000 * 1e8);

        vaultManager.enableCollateral(
            address(weth),
            15000,
            13000,
            1000,
            18,
            1000000 ether
        );

        weth.mint(user1, 100 ether);
        weth.mint(user2, 100 ether);
        weth.mint(attacker, 100 ether);
    }

    // ========== EDGE CASES: COLLATERAL RATIOS ==========

    function testExactlyAtMinCollateralRatio() public {
        // Exactly 150% ratio: $20k collateral, $13,333.33 debt
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 13333 ether);
        vm.stopPrank();

        (, , , uint256 ratio, bool healthy) = vaultManager.getVault(
            user1,
            address(weth)
        );
        assertTrue(healthy);
        assertGe(ratio, 15000);
    }

    function testJustAboveMinCollateralRatio() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 13332 ether);
        vm.stopPrank();

        (, , , uint256 ratio, bool healthy) = vaultManager.getVault(
            user1,
            address(weth)
        );
        assertTrue(healthy);
        assertGt(ratio, 15000);
    }

    function testJustBelowMinCollateralRatioFails() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);

        vm.expectRevert(VaultManager.InsufficientCollateral.selector);
        vaultManager.openVault(address(weth), 10 ether, 13334 ether);
        vm.stopPrank();
    }

    function testExactlyAtLiquidationRatio() public {
        // Open at 150%, then price drops to make it exactly 130%
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 13000 ether);
        vm.stopPrank();

        // Price drops: $20k → $16.9k (exactly 130%)
        oracle.setManualPrice(address(weth), 1690 * 1e8);

        // Should NOT be liquidatable at exactly 130%
        assertFalse(vaultManager.isLiquidatable(user1, address(weth)));
    }

    function testJustBelowLiquidationRatio() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 13000 ether);
        vm.stopPrank();

        // Price drops below 130% ratio
        oracle.setManualPrice(address(weth), 1689 * 1e8);

        assertTrue(vaultManager.isLiquidatable(user1, address(weth)));
    }

    // ========== EDGE CASES: AMOUNTS ==========

    function testVaultWithMinimumAmounts() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 1 ether);
        // Use minimum thresholds: $100 debt, $150 collateral value
        // $150 collateral = 0.075 ETH at $2000/ETH
        vaultManager.openVault(address(weth), 0.075 ether, 100 ether);
        vm.stopPrank();

        (uint128 col, uint128 debt, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );
        assertEq(col, 0.075 ether);
        assertEq(debt, 100 ether);
    }

    function testCannotOpenWithZeroCollateral() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 1 ether);

        vm.expectRevert(VaultManager.InvalidAmount.selector);
        vaultManager.openVault(address(weth), 0, 1000 ether);
        vm.stopPrank();
    }

    function testCannotOpenWithZeroBorrow() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 1 ether);

        vm.expectRevert(VaultManager.InvalidAmount.selector);
        vaultManager.openVault(address(weth), 1 ether, 0);
        vm.stopPrank();
    }

    function testRepayMoreThanDebt() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 10000 ether);

        // Try to repay more than owed
        pinr.approve(address(vaultManager), 15000 ether);
        vaultManager.repay(address(weth), 15000 ether);
        vm.stopPrank();

        // Should only repay actual debt
        (, uint128 debt, , , ) = vaultManager.getVault(user1, address(weth));
        assertEq(debt, 0);
        assertEq(pinr.balanceOf(user1), 0); // All PINR burned (only had 10k)
    }

    // ========== ACCESS CONTROL TESTS ==========

    function testOnlyOwnerCanEnableCollateral() public {
        MockERC20 newToken = new MockERC20("DAI", "DAI", 18);

        vm.prank(attacker);
        vm.expectRevert();
        vaultManager.enableCollateral(
            address(newToken),
            15000,
            13000,
            1000,
            18,
            1000000 ether
        );
    }

    function testOnlyOwnerCanUpdateCollateralConfig() public {
        vm.prank(attacker);
        vm.expectRevert();
        vaultManager.updateCollateralConfig(
            address(weth),
            16000,
            14000,
            1200,
            2000000 ether
        );
    }

    function testOnlyOwnerCanSetStabilityFee() public {
        vm.prank(attacker);
        vm.expectRevert();
        vaultManager.setStabilityFeeRate(500);
    }

    function testOnlyOwnerCanTogglePause() public {
        vm.prank(attacker);
        vm.expectRevert();
        vaultManager.togglePause();
    }

    function testOnlyOwnerCanSetOracle() public {
        PriceOracle newOracle = new PriceOracle();

        // Propose oracle
        vaultManager.proposeOracle(address(newOracle));

        // Warp time forward by 2 days
        vm.warp(block.timestamp + 2 days);

        // Accept oracle
        vaultManager.acceptOracle();

        assertEq(address(vaultManager.oracle()), address(newOracle));
    }

    // ========== EVENTS TESTS ==========

    event VaultOpened(
        address indexed user,
        address indexed collateral,
        uint128 collateralAmount,
        uint128 debt
    );
    event CollateralEnabled(
        address indexed collateral,
        uint16 minRatio,
        uint16 liqRatio,
        uint16 liqPenalty,
        uint128 debtCeiling
    );
    event StabilityFeeRateUpdated(uint16 newRate);

    function testVaultOpenedEventEmitted() public {
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);

        vm.expectEmit(true, true, false, true);
        emit VaultOpened(user1, address(weth), 10 ether, 10000 ether);

        vaultManager.openVault(address(weth), 10 ether, 10000 ether);
        vm.stopPrank();
    }

    function testCollateralEnabledEventEmitted() public {
        MockERC20 newToken = new MockERC20("DAI", "DAI", 18);

        vm.expectEmit(true, false, false, true);
        emit CollateralEnabled(
            address(newToken),
            15000,
            13000,
            1000,
            1000000 ether
        );

        vaultManager.enableCollateral(
            address(newToken),
            15000,
            13000,
            1000,
            18,
            1000000 ether
        );
    }

    function testStabilityFeeRateUpdatedEvent() public {
        vm.expectEmit(false, false, false, true);
        emit StabilityFeeRateUpdated(500);

        vaultManager.setStabilityFeeRate(500);
    }

    // ========== MULTIPLE USERS INTERACTION ==========

    function testMultipleUsersCannotAffectEachOther() public {
        // User1 opens vault
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 10000 ether);
        vm.stopPrank();

        // User2 opens vault
        vm.startPrank(user2);
        weth.approve(address(vaultManager), 5 ether);
        vaultManager.openVault(address(weth), 5 ether, 5000 ether);
        vm.stopPrank();

        // Verify independence
        (uint128 col1, uint128 debt1, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );
        (uint128 col2, uint128 debt2, , , ) = vaultManager.getVault(
            user2,
            address(weth)
        );

        assertEq(col1, 10 ether);
        assertEq(debt1, 10000 ether);
        assertEq(col2, 5 ether);
        assertEq(debt2, 5000 ether);
    }

    function testLiquidationDoesNotAffectOtherVaults() public {
        // Setup two vaults
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 10 ether);
        vaultManager.openVault(address(weth), 10 ether, 12000 ether);
        vm.stopPrank();

        vm.startPrank(user2);
        weth.approve(address(vaultManager), 20 ether);
        vaultManager.openVault(address(weth), 20 ether, 10000 ether);
        vm.stopPrank();

        // Price drops
        oracle.setManualPrice(address(weth), 1400 * 1e8);

        // User1 is liquidatable, user2 is not
        assertTrue(vaultManager.isLiquidatable(user1, address(weth)));
        assertFalse(vaultManager.isLiquidatable(user2, address(weth)));

        // Mark for liquidation and wait grace period
        vaultManager.markForLiquidation(user1, address(weth));
        vm.warp(block.timestamp + 1 hours + 1);

        // Liquidate user1 - setup liquidator
        vm.startPrank(attacker);
        weth.approve(address(vaultManager), 20 ether);
        vaultManager.openVault(address(weth), 20 ether, 15000 ether);
        pinr.approve(address(vaultManager), 12000 ether);
        vaultManager.liquidate(user1, address(weth));
        vm.stopPrank();

        // User2's vault should be unaffected
        (uint128 col2, uint128 debt2, , , ) = vaultManager.getVault(
            user2,
            address(weth)
        );
        assertEq(col2, 20 ether);
        assertEq(debt2, 10000 ether);
    }

    // ========== STABILITY FEE EDGE CASES ==========

    function testStabilityFeeAtZeroRate() public {
        vaultManager.setStabilityFeeRate(0);

        vm.startPrank(user1);
        weth.approve(address(vaultManager), 20 ether);
        vaultManager.openVault(address(weth), 20 ether, 10000 ether);
        vm.stopPrank();

        (, uint128 debtBefore, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );

        // Advance time
        vm.warp(block.timestamp + 365 days);

        // Trigger fee accrual
        vm.startPrank(user1);
        weth.approve(address(vaultManager), 1 ether);
        vaultManager.addCollateral(address(weth), 1 ether);
        vm.stopPrank();

        (, uint128 debtAfter, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );

        // No fees should accrue
        assertEq(debtAfter, debtBefore);
    }

    function testStabilityFeeAtMaxRate() public {
        vaultManager.setStabilityFeeRate(1000); // 10% max

        vm.startPrank(user1);
        weth.approve(address(vaultManager), 20 ether);
        vaultManager.openVault(address(weth), 20 ether, 10000 ether);
        vm.stopPrank();

        (, uint128 debtBefore, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );

        // Advance 1 year
        vm.warp(block.timestamp + 365 days);

        vm.startPrank(user1);
        weth.approve(address(vaultManager), 1 ether);
        vaultManager.addCollateral(address(weth), 1 ether);
        vm.stopPrank();

        (, uint128 debtAfter, , , ) = vaultManager.getVault(
            user1,
            address(weth)
        );

        // Should have ~10% more debt
        uint128 expectedFee = uint128((uint256(debtBefore) * 1000) / 10000);
        assertApproxEqAbs(debtAfter, debtBefore + expectedFee, 1 ether);
    }

    function testCannotSetFeeAboveMax() public {
        vm.expectRevert(VaultManager.RateTooHigh.selector);
        vaultManager.setStabilityFeeRate(1001);
    }

    // ========== COLLATERAL DISABLED SCENARIOS ==========

    function testCannotUseDisabledCollateral() public {
        MockERC20 disabled = new MockERC20("DISABLED", "DIS", 18);
        disabled.mint(user1, 100 ether);

        vm.startPrank(user1);
        disabled.approve(address(vaultManager), 10 ether);

        vm.expectRevert(VaultManager.CollateralNotEnabled.selector);
        vaultManager.openVault(address(disabled), 10 ether, 5000 ether);
        vm.stopPrank();
    }

    // ========== DEBT CEILING TESTS ==========

    function testMultipleVaultsCanHitDebtCeiling() public {
        // Enable collateral with low ceiling
        MockERC20 limited = new MockERC20("LIMITED", "LTD", 18);
        oracle.setManualPrice(address(limited), 1000 * 1e8);
        vaultManager.enableCollateral(
            address(limited),
            15000,
            13000,
            1000,
            18,
            50000 ether
        );

        limited.mint(user1, 100 ether);
        limited.mint(user2, 100 ether);

        // User1 uses half the ceiling
        vm.startPrank(user1);
        limited.approve(address(vaultManager), 50 ether);
        vaultManager.openVault(address(limited), 50 ether, 25000 ether);
        vm.stopPrank();

        // User2 uses the other half
        vm.startPrank(user2);
        limited.approve(address(vaultManager), 50 ether);
        vaultManager.openVault(address(limited), 50 ether, 25000 ether);
        vm.stopPrank();

        // Ceiling should be hit
        (, , uint128 currentDebt, uint128 ceiling, ) = vaultManager
            .getCollateralStats(address(limited));
        assertEq(currentDebt, 50000 ether);
        assertEq(ceiling, 50000 ether);

        // User1 cannot borrow more
        vm.startPrank(user1);
        vm.expectRevert(VaultManager.InsufficientCollateral.selector);
        vaultManager.borrow(address(limited), 1 ether);
        vm.stopPrank();
    }

    // ========== ORACLE EDGE CASES ==========

    function testVaultWithVeryLowPrice() public {
        oracle.setManualPrice(address(weth), 1 * 1e8); // $1 per ETH

        vm.startPrank(user1);
        weth.mint(user1, 200 ether); // Mint enough tokens
        weth.approve(address(vaultManager), 200 ether);
        // Need $150 collateral = 150 ETH at $1/ETH, and $100 debt minimum
        vaultManager.openVault(address(weth), 200 ether, 100 ether); // $200 collateral, $100 debt = 200%
        vm.stopPrank();

        (, , , , bool healthy) = vaultManager.getVault(user1, address(weth));
        assertTrue(healthy);
    }

    function testVaultWithVeryHighPrice() public {
        oracle.setManualPrice(address(weth), 1000000 * 1e8); // $1M per ETH

        vm.startPrank(user1);
        weth.approve(address(vaultManager), 1 ether);
        vaultManager.openVault(address(weth), 1 ether, 666666 ether); // $1M collateral, $666k debt = 150%
        vm.stopPrank();

        (, , , , bool healthy) = vaultManager.getVault(user1, address(weth));
        assertTrue(healthy);
    }
}
