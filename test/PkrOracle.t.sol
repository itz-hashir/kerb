// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "solady/auth/Ownable.sol";

import {PkrOracle} from "../src/PkrOracle.sol";
import {KerbRoles} from "../src/interfaces/IKerb.sol";

contract PkrOracleTest is Test {
    PkrOracle internal oracle;

    address internal updater = address(0x1111);
    address internal stranger = address(0x4444);

    /// @dev 276.42 PKR per USD, 8 decimals.
    uint256 internal constant P0 = 276_42000000;

    event PriceUpdated(uint256 oldPrice, uint256 newPrice, uint256 updatedAt);
    event MaxStalePeriodUpdated(uint256 oldPeriod, uint256 newPeriod);
    event MaxDeviationBpsUpdated(uint256 oldBps, uint256 newBps);

    function setUp() public {
        oracle = new PkrOracle();
        oracle.grantRoles(updater, KerbRoles.UPDATER);
    }

    /* ------------------------------ defaults ------------------------------ */

    function test_Defaults() public view {
        assertEq(oracle.owner(), address(this));
        assertEq(oracle.maxStalePeriod(), 1 days);
        assertEq(oracle.maxDeviationBps(), 500);
        assertEq(oracle.latestPrice(), 0);
        assertEq(oracle.updatedAt(), 0);
    }

    /* ------------------------------- reads -------------------------------- */

    function test_SetPriceThenLatestAndPrice() public {
        uint256 t0 = block.timestamp;

        vm.expectEmit(true, true, true, true, address(oracle));
        emit PriceUpdated(0, P0, t0);

        vm.prank(updater);
        oracle.setPrice(P0);

        (uint256 p, uint256 at) = oracle.latest();
        assertEq(p, P0);
        assertEq(at, t0);
        assertEq(oracle.price(), P0);
    }

    function test_PriceRevertsWhenNeverSet() public {
        vm.expectRevert(abi.encodeWithSelector(PkrOracle.PriceNotSet.selector));
        oracle.price();
    }

    function test_PriceIsFreshAtExactBoundaryAndStaleOneSecondLater() public {
        vm.prank(updater);
        oracle.setPrice(P0);
        uint256 pushedAt = block.timestamp;

        vm.warp(pushedAt + 1 days);
        assertEq(oracle.price(), P0);

        vm.warp(pushedAt + 1 days + 1);
        vm.expectRevert(abi.encodeWithSelector(PkrOracle.StalePrice.selector, pushedAt, 1 days));
        oracle.price();
    }

    function test_StaleLatestStillReadable() public {
        vm.prank(updater);
        oracle.setPrice(P0);
        uint256 pushedAt = block.timestamp;

        vm.warp(pushedAt + 3 days);

        (uint256 p, uint256 at) = oracle.latest();
        assertEq(p, P0);
        assertEq(at, pushedAt);
    }

    /* ---------------------------- step breaker ---------------------------- */

    function test_DeviationUpReverts() public {
        vm.prank(updater);
        oracle.setPrice(P0);

        // (300 - 276.42) / 276.42 = 853bps > 500bps.
        vm.prank(updater);
        vm.expectRevert(abi.encodeWithSelector(PkrOracle.DeviationTooLarge.selector, P0, 300e8, 853));
        oracle.setPrice(300e8);

        (uint256 p,) = oracle.latest();
        assertEq(p, P0);
    }

    function test_DeviationDownReverts() public {
        vm.prank(updater);
        oracle.setPrice(100e8);

        // (100 - 50) / 100 = 5000bps > 500bps.
        vm.prank(updater);
        vm.expectRevert(abi.encodeWithSelector(PkrOracle.DeviationTooLarge.selector, 100e8, 50e8, 5_000));
        oracle.setPrice(50e8);
    }

    function test_DeviationExactlyAtBoundAllowed() public {
        vm.prank(updater);
        oracle.setPrice(100e8);

        // +5% is exactly 500bps, which is allowed (only "greater than" blocks).
        vm.prank(updater);
        oracle.setPrice(105e8);
        assertEq(oracle.price(), 105e8);

        // -5% from 105 is 4.76%, also allowed.
        vm.prank(updater);
        oracle.setPrice(99.75e8);
        assertEq(oracle.price(), 99.75e8);
    }

    function test_DeviationOneBpsOverBoundReverts() public {
        vm.prank(updater);
        oracle.setPrice(100e8);

        // 105.01 vs 100 = 501bps.
        vm.prank(updater);
        vm.expectRevert(abi.encodeWithSelector(PkrOracle.DeviationTooLarge.selector, 100e8, 105.01e8, 501));
        oracle.setPrice(105.01e8);
    }

    function test_FirstSetSkipsBreaker() public {
        // No reference price: a huge first value must be accepted.
        vm.prank(updater);
        oracle.setPrice(1_000e8);
        assertEq(oracle.price(), 1_000e8);

        // From then on the breaker applies.
        vm.prank(updater);
        vm.expectRevert();
        oracle.setPrice(2_000e8);
    }

    function test_ZeroPriceReverts() public {
        vm.prank(updater);
        vm.expectRevert(abi.encodeWithSelector(PkrOracle.ZeroPrice.selector));
        oracle.setPrice(0);
    }

    function test_SetPriceUnauthorized() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        oracle.setPrice(P0);

        // Owner path also works.
        oracle.setPrice(P0);
        assertEq(oracle.price(), P0);
    }

    function test_PriceTimestampRefreshes() public {
        vm.prank(updater);
        oracle.setPrice(P0);
        uint256 firstPush = block.timestamp;

        vm.warp(firstPush + 1 hours);

        vm.prank(updater);
        oracle.setPrice(P0 + 1e8); // 0.36% move, inside the breaker

        (, uint256 at) = oracle.latest();
        assertEq(at, firstPush + 1 hours);
        assertEq(oracle.price(), P0 + 1e8);
    }

    /* --------------------------- admin setters ---------------------------- */

    function test_SetMaxStalePeriod() public {
        vm.expectEmit(true, true, true, true, address(oracle));
        emit MaxStalePeriodUpdated(1 days, 2 hours);
        oracle.setMaxStalePeriod(2 hours);
        assertEq(oracle.maxStalePeriod(), 2 hours);

        vm.expectRevert(abi.encodeWithSelector(PkrOracle.InvalidMaxStalePeriod.selector));
        oracle.setMaxStalePeriod(0);
    }

    function test_SetMaxDeviationBps() public {
        vm.expectEmit(true, true, true, true, address(oracle));
        emit MaxDeviationBpsUpdated(500, 1_000);
        oracle.setMaxDeviationBps(1_000);
        assertEq(oracle.maxDeviationBps(), 1_000);

        // 100% is the ceiling.
        oracle.setMaxDeviationBps(10_000);

        vm.expectRevert(abi.encodeWithSelector(PkrOracle.InvalidDeviationBps.selector));
        oracle.setMaxDeviationBps(10_001);
    }

    function test_AdminSettersOwnerOnly() public {
        // Even the price updater cannot retune the breakers.
        vm.startPrank(updater);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        oracle.setMaxStalePeriod(1 hours);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        oracle.setMaxDeviationBps(100);
        vm.stopPrank();
    }

    function test_UpdatedBreakerAppliesImmediately() public {
        vm.prank(updater);
        oracle.setPrice(100e8);

        oracle.setMaxDeviationBps(100); // 1%

        vm.prank(updater);
        vm.expectRevert(abi.encodeWithSelector(PkrOracle.DeviationTooLarge.selector, 100e8, 102e8, 200));
        oracle.setPrice(102e8);

        vm.prank(updater);
        oracle.setPrice(101e8); // exactly 100bps, allowed
        assertEq(oracle.price(), 101e8);
    }

    /* --------------------------------- fuzz -------------------------------- */

    function testFuzz_PriceWithinBreakerAccepted(uint256 newPrice) public {
        vm.prank(updater);
        oracle.setPrice(P0);

        uint256 lower = (P0 * (10_000 - 500)) / 10_000 + 1;
        uint256 upper = (P0 * (10_000 + 500)) / 10_000;
        newPrice = bound(newPrice, lower, upper);

        vm.prank(updater);
        oracle.setPrice(newPrice);
        assertEq(oracle.price(), newPrice);
    }

    function testFuzz_PriceOutsideBreakerRejected(uint256 newPrice) public {
        vm.prank(updater);
        oracle.setPrice(P0);

        newPrice = bound(newPrice, P0 + (P0 * 501) / 10_000 + 1, type(uint128).max);

        vm.prank(updater);
        vm.expectRevert();
        oracle.setPrice(newPrice);
    }
}