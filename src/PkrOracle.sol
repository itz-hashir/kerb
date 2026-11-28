// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {OwnableRoles} from "solady/auth/OwnableRoles.sol";

import {IPkrOracle, KerbRoles} from "./interfaces/IKerb.sol";

/// @title PkrOracle — attested USD/PKR push oracle
/// @notice No production PKR feed exists (Pyth's USD/PKR is "coming soon"), so Kerb
///         publishes its own price: PKR per 1 USD with 8 decimals (276.42 -> 27_642_000_000).
/// @dev Two independent breakers protect every consumer:
///      - staleness: `price()` reverts once the last push is older than `maxStalePeriod`,
///        so swaps can never settle on a frozen feed;
///      - step breaker: a single update may not move the price by more than
///        `maxDeviationBps` (basis points, 1e4 = 100%), so one bad signature cannot
///        reprice the whole peg. The very first update has no reference and is exempt.
///      `latest()` never reverts: indexers and the UI still see the last value and its
///      timestamp, while state-changing flows use `price()` and fail closed.
///      Roles: `UPDATER` pushes prices; the owner administers the breaker parameters.
contract PkrOracle is OwnableRoles, IPkrOracle {
    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                       CUSTOM ERRORS                        */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev No price has ever been pushed; `updatedAt == 0` is the sentinel.
    error PriceNotSet();
    /// @dev A zero price would divide by zero downstream.
    error ZeroPrice();
    /// @dev The last push is older than `maxStalePeriod`.
    error StalePrice(uint256 updatedAt, uint256 maxStalePeriod);
    /// @dev A single update moved the price further than the step breaker allows.
    error DeviationTooLarge(uint256 oldPrice, uint256 newPrice, uint256 deviationBps);
    /// @dev `maxStalePeriod` must be non-zero, otherwise every read reverts.
    error InvalidMaxStalePeriod();
    /// @dev `maxDeviationBps` cannot exceed 100% (10_000 bps).
    error InvalidDeviationBps();

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                           EVENTS                           */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev Emitted on every accepted price push.
    event PriceUpdated(uint256 oldPrice, uint256 newPrice, uint256 updatedAt);
    /// @dev Emitted when the staleness window changes.
    event MaxStalePeriodUpdated(uint256 oldPeriod, uint256 newPeriod);
    /// @dev Emitted when the per-update step breaker changes.
    event MaxDeviationBpsUpdated(uint256 oldBps, uint256 newBps);

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          STORAGE                           */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev Basis point denominator.
    uint256 public constant BPS = 10_000;
    /// @dev Hard ceiling for `maxDeviationBps`: the breaker value is a fraction of 100%.
    uint256 public constant MAX_DEVIATION_BPS = 10_000;

    /// @notice Last accepted USD/PKR price, 8 decimals (PKR per 1 USD).
    uint256 public latestPrice;
    /// @notice Timestamp of the last accepted push (0 = never pushed).
    uint256 public updatedAt;
    /// @notice Age after which `price()` reverts, in seconds.
    uint256 public maxStalePeriod;
    /// @notice Maximum absolute move allowed per push, in basis points.
    uint256 public maxDeviationBps;

    constructor() {
        _initializeOwner(msg.sender);
        // Fuji/testnet defaults: one day of tolerance, 5% step breaker. The owner
        // retunes both through the admin setters before mainnet use.
        maxStalePeriod = 1 days;
        maxDeviationBps = 500;
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          READS                             */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @inheritdoc IPkrOracle
    /// @dev Reverts when the feed has never been pushed or is stale.
    function price() external view returns (uint256) {
        uint256 sum = updatedAt;
        if (sum == 0) revert PriceNotSet();
        if (block.timestamp - sum > maxStalePeriod) revert StalePrice(sum, maxStalePeriod);
        return latestPrice;
    }

    /// @inheritdoc IPkrOracle
    /// @dev Never reverts; consumers that need protection must call `price()`.
    function latest() external view returns (uint256, uint256) {
        return (latestPrice, updatedAt);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          WRITES                            */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @notice Push a new USD/PKR price.
    /// @dev Reverts with `DeviationTooLarge` when the absolute move versus the last
    ///      pushed price exceeds `maxDeviationBps`. The denominator is the previous
    ///      price, so a 5% breaker allows 500bps up or down. The first-ever push has
    ///      no reference price and skips the breaker.
    /// @param newPrice New price in PKR per USD, 8 decimals.
    function setPrice(uint256 newPrice) external onlyOwnerOrRoles(KerbRoles.UPDATER) {
        if (newPrice == 0) revert ZeroPrice();

        uint256 oldPrice = latestPrice;
        if (updatedAt != 0) {
            uint256 diff = newPrice > oldPrice ? newPrice - oldPrice : oldPrice - newPrice;
            uint256 deviationBps = (diff * BPS) / oldPrice;
            if (deviationBps > maxDeviationBps) {
                revert DeviationTooLarge(oldPrice, newPrice, deviationBps);
            }
        }

        latestPrice = newPrice;
        updatedAt = block.timestamp;
        emit PriceUpdated(oldPrice, newPrice, block.timestamp);
    }

    /// @notice Set the staleness window. Owner only (breaker configuration).
    /// @param newPeriod New window in seconds; must be non-zero.
    function setMaxStalePeriod(uint256 newPeriod) external onlyOwner {
        if (newPeriod == 0) revert InvalidMaxStalePeriod();
        emit MaxStalePeriodUpdated(maxStalePeriod, newPeriod);
        maxStalePeriod = newPeriod;
    }

    /// @notice Set the per-push step breaker. Owner only (breaker configuration).
    /// @param newBps New maximum absolute deviation in basis points (<= 10_000).
    function setMaxDeviationBps(uint256 newBps) external onlyOwner {
        if (newBps > MAX_DEVIATION_BPS) revert InvalidDeviationBps();
        emit MaxDeviationBpsUpdated(maxDeviationBps, newBps);
        maxDeviationBps = newBps;
    }
}