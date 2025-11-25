// SPDX-License-Identifier: MIT
pragma solidity ^0.8.22;

import "@openzeppelin/contracts/access/Ownable.sol";

interface AggregatorV3Interface {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        );
}

/**
 * @title PriceOracle
 * @notice Production-ready price oracle using Chainlink price feeds
 * @dev Supports both Chainlink feeds and manual prices for testing
 */
contract PriceOracle is Ownable {
    
    // Custom errors
    error InvalidAddress();
    error StalePrice();
    error InvalidPrice();
    error PriceNotSet();

    // Chainlink price feed for each asset
    mapping(address => AggregatorV3Interface) public priceFeeds;
    
    // Fallback manual prices (for testing or when Chainlink unavailable)
    mapping(address => uint256) public manualPrices;
    
    // Use Chainlink or manual price
    mapping(address => bool) public useChainlink;
    
    // Maximum staleness (24 hours)
    uint256 public constant MAX_DELAY = 24 hours;
    
    // Events
    event PriceFeedSet(address indexed asset, address indexed feed);
    event ManualPriceSet(address indexed asset, uint256 price);
    event ChainlinkToggled(address indexed asset, bool useChainlink);

    constructor() Ownable(msg.sender) {}

    /**
     * @notice Set Chainlink price feed for an asset
     * @param asset The asset address
     * @param feed The Chainlink price feed address
     */
    function setPriceFeed(address asset, address feed) external onlyOwner {
        if (asset == address(0) || feed == address(0)) revert InvalidAddress();
        
        priceFeeds[asset] = AggregatorV3Interface(feed);
        useChainlink[asset] = true;
        
        emit PriceFeedSet(asset, feed);
    }

    /**
     * @notice Set manual price for an asset (fallback or testing)
     * @param asset The asset address
     * @param price The price in USD, scaled by 1e8
     */
    function setManualPrice(address asset, uint256 price) external onlyOwner {
        if (asset == address(0)) revert InvalidAddress();
        if (price == 0) revert InvalidPrice();
        
        manualPrices[asset] = price;
        emit ManualPriceSet(asset, price);
    }

    /**
     * @notice Toggle between Chainlink and manual price
     * @param asset The asset address
     * @param _useChainlink True to use Chainlink, false for manual
     */
    function toggleChainlink(address asset, bool _useChainlink) external onlyOwner {
        useChainlink[asset] = _useChainlink;
        emit ChainlinkToggled(asset, _useChainlink);
    }

    /**
     * @notice Get the price of an asset
     * @param asset The asset address
     * @return The price in USD, scaled by 1e8
     */
    function getPrice(address asset) external view returns (uint256) {
        if (useChainlink[asset]) {
            return _getChainlinkPrice(asset);
        } else {
            return _getManualPrice(asset);
        }
    }

    /**
     * @notice Get the USD value of a given amount of an asset
     * @param asset The asset address
     * @param amount The amount of the asset
     * @param assetDecimals The decimals of the asset
     * @return The USD value, scaled by 1e18
     */
    function getValueInUSD(
        address asset,
        uint256 amount,
        uint8 assetDecimals
    ) external view returns (uint256) {
        uint256 price = useChainlink[asset] 
            ? _getChainlinkPrice(asset) 
            : _getManualPrice(asset);
        
        // Convert to 18 decimals for consistency
        // value = (amount * price) / (10^assetDecimals)
        // price is in 8 decimals, so we need to normalize
        return (amount * price * 1e18) / (10**assetDecimals) / 1e8;
    }

    /**
     * @notice Get price from Chainlink feed
     */
    function _getChainlinkPrice(address asset) internal view returns (uint256) {
        AggregatorV3Interface feed = priceFeeds[asset];
        if (address(feed) == address(0)) revert PriceNotSet();

        (
            uint80 roundId,
            int256 answer,
            ,
            uint256 updatedAt,
            uint80 answeredInRound
        ) = feed.latestRoundData();

        // Check for stale price
        if (updatedAt == 0 || answeredInRound < roundId) revert StalePrice();
        if (block.timestamp - updatedAt > MAX_DELAY) revert StalePrice();
        if (answer <= 0) revert InvalidPrice();

        // Chainlink prices are in 8 decimals
        return uint256(answer);
    }

    /**
     * @notice Get manual price
     */
    function _getManualPrice(address asset) internal view returns (uint256) {
        uint256 price = manualPrices[asset];
        if (price == 0) revert PriceNotSet();
        return price;
    }

    /**
     * @notice Check if price feed is valid and recent
     */
    function isPriceValid(address asset) external view returns (bool) {
        if (!useChainlink[asset]) {
            return manualPrices[asset] > 0;
        }

        AggregatorV3Interface feed = priceFeeds[asset];
        if (address(feed) == address(0)) return false;

        try feed.latestRoundData() returns (
            uint80 roundId,
            int256 answer,
            uint256,
            uint256 updatedAt,
            uint80 answeredInRound
        ) {
            if (updatedAt == 0 || answeredInRound < roundId) return false;
            if (block.timestamp - updatedAt > MAX_DELAY) return false;
            if (answer <= 0) return false;
            return true;
        } catch {
            return false;
        }
    }
}
