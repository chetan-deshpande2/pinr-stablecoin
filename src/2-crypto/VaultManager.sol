// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "lib/openzeppelin-contracts-upgradeable/contracts/access/OwnableUpgradeable.sol";
import "lib/openzeppelin-contracts-upgradeable/contracts/security/ReentrancyGuardUpgradeable.sol";
import "lib/openzeppelin-contracts-upgradeable/contracts/proxy/utils/Initializable.sol";
import "lib/openzeppelin-contracts-upgradeable/contracts/proxy/utils/UUPSUpgradeable.sol";
import "../shared/PriceOracle.sol";
import "./PINRCrypto.sol";

contract VaultManager is
    Initializable,
    OwnableUpgradeable,
    ReentrancyGuardUpgradeable,
    UUPSUpgradeable
{
    using SafeERC20 for IERC20;

    error VaultAlreadyExists();
    error VaultDoesNotExist();
    error InvalidAmount();
    error InsufficientCollateral();
    error WouldUndercollateralizeVault();
    error NoDebtToRepay();
    error VaultIsHealthy();
    error InvalidAddress();
    error RateTooHigh();
    error SystemPaused();
    error CollateralNotEnabled();
    error CollateralAlreadyEnabled();
    error DebtTooSmall();
    error CollateralValueTooSmall();
    error LiquidationGracePeriodNotExpired();
    error OutstandingDebtExists();
    error NotInEmergencyMode();

    PINRCrypto public PINR;
    PriceOracle public oracle;

    address public pendingOracle;
    uint256 public oracleChangeTime;
    uint256 public constant ORACLE_DELAY = 2 days;

    uint16 public constant BASIS_POINTS = 10000;
    uint16 public constant MAX_STABILITY_FEE = 1000;
    uint256 public constant SECONDS_PER_YEAR = 365 days;
    uint256 public constant MIN_DEBT = 100e18;
    uint256 public constant MIN_COLLATERAL_VALUE = 150e18;
    uint256 public constant LIQUIDATION_GRACE_PERIOD = 1 hours;

    uint16 public stabilityFeeRate;
    bool public emergencyMode;
    bool public paused;

    struct CollateralConfig {
        bool enabled;
        uint16 minCollateralRatio;
        uint16 liquidationRatio;
        uint16 liquidationPenalty;
        uint8 decimals;
        uint128 totalCollateral;
        uint128 debtCeiling;
        uint128 currentDebt;
    }

    mapping(address => CollateralConfig) public collateralConfigs;
    address[] public enabledCollaterals;

    struct Vault {
        uint128 collateral;
        uint128 debt;
        uint64 lastUpdateTime;
        bool exists;
    }

    mapping(address => mapping(address => Vault)) public vaults;
    mapping(address => mapping(address => uint256)) public liquidationDeadline;

    uint128 public totalDebt;

    event CollateralEnabled(
        address indexed collateral,
        uint16 minRatio,
        uint16 liqRatio,
        uint16 liqPenalty,
        uint128 debtCeiling
    );
    event CollateralConfigUpdated(address indexed collateral);
    event VaultOpened(
        address indexed user,
        address indexed collateral,
        uint128 collateralAmount,
        uint128 debt
    );
    event CollateralAdded(
        address indexed user,
        address indexed collateral,
        uint128 amount
    );
    event CollateralWithdrawn(
        address indexed user,
        address indexed collateral,
        uint128 amount
    );
    event DebtIncreased(
        address indexed user,
        address indexed collateral,
        uint128 amount
    );
    event DebtRepaid(
        address indexed user,
        address indexed collateral,
        uint128 amount
    );
    event VaultLiquidated(
        address indexed user,
        address indexed collateral,
        address indexed liquidator,
        uint128 collateralAmount,
        uint128 debt,
        uint128 penalty
    );
    event StabilityFeeRateUpdated(uint16 newRate);
    event SystemPausedToggled(bool paused);
    event OracleProposed(address indexed newOracle, uint256 effectiveTime);
    event OracleUpdated(address indexed newOracle);
    event MarkedForLiquidation(
        address indexed user,
        address indexed collateral,
        uint256 deadline
    );
    event CollateralDisabled(address indexed collateral);
    event EmergencyModeEnabled();
    event EmergencyWithdrawal(
        address indexed user,
        address indexed collateral,
        uint128 amount
    );

    modifier whenNotPaused() {
        if (paused) revert SystemPaused();
        _;
    }

    modifier collateralEnabled(address collateral) {
        if (!collateralConfigs[collateral].enabled)
            revert CollateralNotEnabled();
        _;
    }

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address _pinr, address _oracle) public initializer {
        __Ownable_init();
        __ReentrancyGuard_init();
        __UUPSUpgradeable_init();

        if (_pinr == address(0) || _oracle == address(0))
            revert InvalidAddress();

        PINR = PINRCrypto(_pinr);
        oracle = PriceOracle(_oracle);
        stabilityFeeRate = 200;
    }

    function _authorizeUpgrade(
        address newImplementation
    ) internal override onlyOwner {}

    function enableCollateral(
        address collateral,
        uint16 minCollateralRatio,
        uint16 liquidationRatio,
        uint16 liquidationPenalty,
        uint8 decimals,
        uint128 debtCeiling
    ) external onlyOwner {
        if (collateral == address(0)) revert InvalidAddress();
        if (collateralConfigs[collateral].enabled)
            revert CollateralAlreadyEnabled();

        collateralConfigs[collateral] = CollateralConfig({
            enabled: true,
            minCollateralRatio: minCollateralRatio,
            liquidationRatio: liquidationRatio,
            liquidationPenalty: liquidationPenalty,
            decimals: decimals,
            totalCollateral: 0,
            debtCeiling: debtCeiling,
            currentDebt: 0
        });

        enabledCollaterals.push(collateral);

        emit CollateralEnabled(
            collateral,
            minCollateralRatio,
            liquidationRatio,
            liquidationPenalty,
            debtCeiling
        );
    }

    function updateCollateralConfig(
        address collateral,
        uint16 minCollateralRatio,
        uint16 liquidationRatio,
        uint16 liquidationPenalty,
        uint128 debtCeiling
    ) external onlyOwner collateralEnabled(collateral) {
        CollateralConfig storage config = collateralConfigs[collateral];

        config.minCollateralRatio = minCollateralRatio;
        config.liquidationRatio = liquidationRatio;
        config.liquidationPenalty = liquidationPenalty;
        config.debtCeiling = debtCeiling;

        emit CollateralConfigUpdated(collateral);
    }

    function openVault(
        address collateral,
        uint128 collateralAmount,
        uint128 borrowAmount
    ) external nonReentrant whenNotPaused collateralEnabled(collateral) {
        Vault storage vault = vaults[msg.sender][collateral];
        if (vault.exists) revert VaultAlreadyExists();
        if (collateralAmount == 0 || borrowAmount == 0) revert InvalidAmount();

        CollateralConfig storage config = collateralConfigs[collateral];

        unchecked {
            if (config.currentDebt + borrowAmount > config.debtCeiling) {
                revert InsufficientCollateral();
            }
        }

        if (borrowAmount < MIN_DEBT) revert DebtTooSmall();

        uint256 collateralValue = _getCollateralValue(
            collateral,
            collateralAmount
        );
        if (collateralValue < MIN_COLLATERAL_VALUE)
            revert CollateralValueTooSmall();

        uint256 requiredCollateral;
        unchecked {
            requiredCollateral =
                (uint256(borrowAmount) * config.minCollateralRatio) /
                BASIS_POINTS;
        }

        if (collateralValue < requiredCollateral)
            revert InsufficientCollateral();

        IERC20(collateral).safeTransferFrom(
            msg.sender,
            address(this),
            collateralAmount
        );

        vault.collateral = collateralAmount;
        vault.debt = borrowAmount;
        vault.lastUpdateTime = uint64(block.timestamp);
        vault.exists = true;

        unchecked {
            config.totalCollateral += collateralAmount;
            config.currentDebt += borrowAmount;
            totalDebt += borrowAmount;
        }

        PINR.mint(msg.sender, borrowAmount);

        emit VaultOpened(
            msg.sender,
            collateral,
            collateralAmount,
            borrowAmount
        );
    }

    function addCollateral(
        address collateral,
        uint128 amount
    ) external nonReentrant whenNotPaused collateralEnabled(collateral) {
        Vault storage vault = vaults[msg.sender][collateral];
        if (!vault.exists) revert VaultDoesNotExist();
        if (amount == 0) revert InvalidAmount();

        _accrueStabilityFee(vault);

        IERC20(collateral).safeTransferFrom(msg.sender, address(this), amount);

        unchecked {
            vault.collateral += amount;
            collateralConfigs[collateral].totalCollateral += amount;
        }

        emit CollateralAdded(msg.sender, collateral, amount);
    }

    function withdrawCollateral(
        address collateral,
        uint128 amount
    ) external nonReentrant whenNotPaused collateralEnabled(collateral) {
        Vault storage vault = vaults[msg.sender][collateral];
        CollateralConfig storage config = collateralConfigs[collateral];

        if (!vault.exists) revert VaultDoesNotExist();
        if (amount == 0 || amount > vault.collateral) revert InvalidAmount();

        _accrueStabilityFee(vault);

        uint128 debt = vault.debt;

        if (debt > 0) {
            uint128 newCollateral;
            unchecked {
                newCollateral = vault.collateral - amount;
            }

            uint256 newCollateralValue = _getCollateralValue(
                collateral,
                newCollateral
            );
            uint256 requiredCollateral;
            unchecked {
                requiredCollateral =
                    (uint256(debt) * config.minCollateralRatio) /
                    BASIS_POINTS;
            }

            if (newCollateralValue < requiredCollateral)
                revert WouldUndercollateralizeVault();
        }

        unchecked {
            vault.collateral -= amount;
            config.totalCollateral -= amount;
        }

        IERC20(collateral).safeTransfer(msg.sender, amount);

        emit CollateralWithdrawn(msg.sender, collateral, amount);
    }

    function borrow(
        address collateral,
        uint128 amount
    ) external nonReentrant whenNotPaused collateralEnabled(collateral) {
        Vault storage vault = vaults[msg.sender][collateral];
        CollateralConfig storage config = collateralConfigs[collateral];

        if (!vault.exists) revert VaultDoesNotExist();
        if (amount == 0) revert InvalidAmount();

        _accrueStabilityFee(vault);

        uint128 newDebt;
        unchecked {
            newDebt = vault.debt + amount;

            if (config.currentDebt + amount > config.debtCeiling) {
                revert InsufficientCollateral();
            }
        }

        uint256 collateralValue = _getCollateralValue(
            collateral,
            vault.collateral
        );
        uint256 requiredCollateral;
        unchecked {
            requiredCollateral =
                (uint256(newDebt) * config.minCollateralRatio) /
                BASIS_POINTS;
        }

        if (collateralValue < requiredCollateral)
            revert InsufficientCollateral();

        vault.debt = newDebt;
        unchecked {
            config.currentDebt += amount;
            totalDebt += amount;
        }

        PINR.mint(msg.sender, amount);

        emit DebtIncreased(msg.sender, collateral, amount);
    }

    function repay(
        address collateral,
        uint128 amount
    ) external nonReentrant whenNotPaused collateralEnabled(collateral) {
        Vault storage vault = vaults[msg.sender][collateral];
        if (vault.debt == 0) revert NoDebtToRepay();

        _accrueStabilityFee(vault);

        uint128 repayAmount = amount > vault.debt ? vault.debt : amount;

        PINR.burn(msg.sender, repayAmount);

        unchecked {
            vault.debt -= repayAmount;
            collateralConfigs[collateral].currentDebt -= repayAmount;
            totalDebt -= repayAmount;
        }

        emit DebtRepaid(msg.sender, collateral, repayAmount);
    }

    function closeVault(
        address collateral
    ) external nonReentrant whenNotPaused collateralEnabled(collateral) {
        Vault storage vault = vaults[msg.sender][collateral];
        if (!vault.exists) revert VaultDoesNotExist();

        _accrueStabilityFee(vault);

        uint128 debt = vault.debt;
        uint128 collateralAmount = vault.collateral;

        if (debt > 0) {
            PINR.burn(msg.sender, debt);
            unchecked {
                collateralConfigs[collateral].currentDebt -= debt;
                totalDebt -= debt;
            }
        }

        delete vaults[msg.sender][collateral];
        unchecked {
            collateralConfigs[collateral].totalCollateral -= collateralAmount;
        }

        IERC20(collateral).safeTransfer(msg.sender, collateralAmount);

        emit DebtRepaid(msg.sender, collateral, debt);
        emit CollateralWithdrawn(msg.sender, collateral, collateralAmount);
    }

    /**
     * @notice Mark vault for liquidation
     */
    function markForLiquidation(
        address user,
        address collateral
    ) external collateralEnabled(collateral) {
        Vault storage vault = vaults[user][collateral];
        if (!vault.exists) revert VaultDoesNotExist();

        _accrueStabilityFee(vault);

        if (!_isLiquidatable(collateral, vault.collateral, vault.debt))
            revert VaultIsHealthy();

        liquidationDeadline[user][collateral] =
            block.timestamp +
            LIQUIDATION_GRACE_PERIOD;
        emit MarkedForLiquidation(
            user,
            collateral,
            liquidationDeadline[user][collateral]
        );
    }

    /**
     * @notice Liquidate undercollateralized vault
     */
    function liquidate(
        address user,
        address collateral
    ) external nonReentrant collateralEnabled(collateral) {
        Vault storage vault = vaults[user][collateral];
        if (!vault.exists) revert VaultDoesNotExist();

        if (block.timestamp < liquidationDeadline[user][collateral]) {
            revert LiquidationGracePeriodNotExpired();
        }

        _accrueStabilityFee(vault);

        uint128 debt = vault.debt;
        uint128 collateralAmount = vault.collateral;

        if (!_isLiquidatable(collateral, collateralAmount, debt))
            revert VaultIsHealthy();

        CollateralConfig storage config = collateralConfigs[collateral];

        uint128 penaltyAmount;
        uint128 liquidatorCollateral;

        unchecked {
            penaltyAmount = uint128(
                (uint256(collateralAmount) * config.liquidationPenalty) /
                    BASIS_POINTS
            );
            liquidatorCollateral = collateralAmount + penaltyAmount;
        }

        PINR.burn(msg.sender, debt);

        delete vaults[user][collateral];
        liquidationDeadline[user][collateral] = 0;

        unchecked {
            config.totalCollateral -= collateralAmount;
            config.currentDebt -= debt;
            totalDebt -= debt;
        }

        IERC20(collateral).safeTransfer(msg.sender, liquidatorCollateral);

        emit VaultLiquidated(
            user,
            collateral,
            msg.sender,
            collateralAmount,
            debt,
            penaltyAmount
        );
    }

    function _accrueStabilityFee(Vault storage vault) internal {
        uint128 debt = vault.debt;
        if (debt == 0) return;

        uint64 lastUpdate = vault.lastUpdateTime;
        uint64 currentTime = uint64(block.timestamp);

        unchecked {
            uint64 timeElapsed = currentTime - lastUpdate;
            if (timeElapsed == 0) return;

            uint256 fee = (uint256(debt) *
                stabilityFeeRate *
                timeElapsed *
                1e18) / (BASIS_POINTS * SECONDS_PER_YEAR * 1e18);

            if (fee > 0) {
                uint128 fee128;
                if (
                    fee > type(uint128).max ||
                    fee > type(uint128).max - vault.debt
                ) {
                    fee128 = type(uint128).max - vault.debt;
                } else {
                    fee128 = uint128(fee);
                }
                vault.debt += fee128;
                totalDebt += fee128;
            }

            vault.lastUpdateTime = currentTime;
        }
    }

    function _getCollateralValue(
        address collateral,
        uint128 amount
    ) internal view returns (uint256) {
        return
            oracle.getValueInUSD(
                collateral,
                amount,
                collateralConfigs[collateral].decimals
            );
    }

    function _isLiquidatable(
        address collateral,
        uint128 collateralAmount,
        uint128 debt
    ) internal view returns (bool) {
        if (debt == 0) return false;

        uint256 collateralValue = _getCollateralValue(
            collateral,
            collateralAmount
        );
        uint256 liquidationThreshold;

        unchecked {
            liquidationThreshold =
                (uint256(debt) *
                    collateralConfigs[collateral].liquidationRatio) /
                BASIS_POINTS;
        }

        return collateralValue < liquidationThreshold;
    }

    function getVault(
        address user,
        address collateral
    )
        external
        view
        returns (
            uint128 collateralAmount,
            uint128 debt,
            uint256 collateralValue,
            uint256 collateralizationRatio,
            bool isHealthy
        )
    {
        Vault memory vault = vaults[user][collateral];
        collateralAmount = vault.collateral;
        debt = vault.debt;

        if (collateralAmount > 0) {
            collateralValue = _getCollateralValue(collateral, collateralAmount);
            if (debt > 0) {
                unchecked {
                    collateralizationRatio =
                        (collateralValue * BASIS_POINTS) /
                        debt;
                    isHealthy =
                        collateralizationRatio >=
                        collateralConfigs[collateral].liquidationRatio;
                }
            } else {
                collateralizationRatio = type(uint256).max;
                isHealthy = true;
            }
        }
    }

    function isLiquidatable(
        address user,
        address collateral
    ) external view returns (bool) {
        Vault memory vault = vaults[user][collateral];
        return _isLiquidatable(collateral, vault.collateral, vault.debt);
    }

    function getEnabledCollaterals() external view returns (address[] memory) {
        return enabledCollaterals;
    }

    function getCollateralStats(
        address collateral
    )
        external
        view
        returns (
            bool enabled,
            uint128 totalCollateral,
            uint128 currentDebt,
            uint128 debtCeiling,
            uint256 utilizationRate
        )
    {
        CollateralConfig memory config = collateralConfigs[collateral];
        enabled = config.enabled;
        totalCollateral = config.totalCollateral;
        currentDebt = config.currentDebt;
        debtCeiling = config.debtCeiling;

        if (debtCeiling > 0) {
            unchecked {
                utilizationRate =
                    (uint256(currentDebt) * BASIS_POINTS) /
                    debtCeiling;
            }
        }
    }

    /**
     * @notice Disable a collateral type
     */
    function disableCollateral(
        address collateral
    ) external onlyOwner collateralEnabled(collateral) {
        CollateralConfig storage config = collateralConfigs[collateral];

        if (config.currentDebt > 0) revert OutstandingDebtExists();

        config.enabled = false;
        emit CollateralDisabled(collateral);
    }

    function setStabilityFeeRate(uint16 newRate) external onlyOwner {
        if (newRate > MAX_STABILITY_FEE) revert RateTooHigh();
        stabilityFeeRate = newRate;
        emit StabilityFeeRateUpdated(newRate);
    }

    function proposeOracle(address newOracle) external onlyOwner {
        if (newOracle == address(0)) revert InvalidAddress();
        pendingOracle = newOracle;
        oracleChangeTime = block.timestamp + ORACLE_DELAY;
        emit OracleProposed(newOracle, oracleChangeTime);
    }

    function acceptOracle() external onlyOwner {
        if (pendingOracle == address(0)) revert InvalidAddress();
        if (block.timestamp < oracleChangeTime) revert SystemPaused();
        oracle = PriceOracle(pendingOracle);
        emit OracleUpdated(pendingOracle);
        pendingOracle = address(0);
        oracleChangeTime = 0;
    }

    function togglePause() external onlyOwner {
        paused = !paused;
        emit SystemPausedToggled(paused);
    }

    /**
     * @notice Enable emergency mode
     */
    function enableEmergencyMode() external onlyOwner {
        emergencyMode = true;
        emit EmergencyModeEnabled();
    }

    /**
     * @notice Emergency withdrawal bypasses all checks
     */
    function emergencyWithdraw(address collateral) external nonReentrant {
        if (!emergencyMode) revert NotInEmergencyMode();

        Vault storage vault = vaults[msg.sender][collateral];
        if (!vault.exists) revert VaultDoesNotExist();

        uint128 amount = vault.collateral;

        delete vaults[msg.sender][collateral];

        unchecked {
            collateralConfigs[collateral].totalCollateral -= amount;
        }

        IERC20(collateral).safeTransfer(msg.sender, amount);

        emit EmergencyWithdrawal(msg.sender, collateral, amount);
    }
}
