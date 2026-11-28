// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "solady/auth/Ownable.sol";
import {ERC20} from "solady/tokens/ERC20.sol";

import {PsxTracker} from "../src/PsxTracker.sol";
import {IPsxReserve, KerbRoles} from "../src/interfaces/IKerb.sol";

contract PsxTrackerTest is Test {
    PsxTracker internal token;

    address internal ap = makeAddr("authorizedParticipant");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal updater = makeAddr("updater");
    address internal stranger = makeAddr("stranger");

    uint256 internal constant ONE = 1e18;
    uint256 internal constant BPS = 10_000;

    function setUp() public {
        token = new PsxTracker("xOGDC");
        token.grantRoles(ap, KerbRoles.AP);
        token.grantRoles(updater, KerbRoles.UPDATER);
        token.setAttestedReserve(1_000_000 * ONE);
    }

    /* ----------------------------- metadata ---------------------------- */

    function test_metadata() public view {
        assertEq(token.name(), "Kerb xStock xOGDC");
        assertEq(token.symbol(), "xOGDC");
        assertEq(token.decimals(), 18);
        assertEq(token.multiplier(), 1e18);
        assertEq(token.attestedReserve(), 1_000_000 * ONE);
        assertEq(IPsxReserve(address(token)).attestedReserve(), 1_000_000 * ONE);
        assertEq(token.hasAllRoles(ap, KerbRoles.AP), true);
    }

    /* -------------------------- AP-gated market ------------------------ */

    function test_ap_can_mint_and_redeem() public {
        vm.prank(ap);
        token.mint(alice, 100 * ONE);

        assertEq(token.balanceOf(alice), 100 * ONE);
        assertEq(token.totalSupply(), 100 * ONE);

        vm.prank(ap);
        token.redeem(alice, 40 * ONE);

        assertEq(token.balanceOf(alice), 60 * ONE);
        assertEq(token.totalSupply(), 60 * ONE);
    }

    function test_non_ap_cannot_mint_or_redeem() public {
        vm.prank(ap);
        token.mint(alice, 100 * ONE);

        vm.prank(alice);
        vm.expectRevert(Ownable.Unauthorized.selector);
        token.mint(alice, 1);

        vm.prank(stranger);
        vm.expectRevert(Ownable.Unauthorized.selector);
        token.mint(stranger, 1);

        vm.prank(alice);
        vm.expectRevert(Ownable.Unauthorized.selector);
        token.redeem(alice, 1);
    }

    function test_owner_without_ap_role_cannot_mint() public {
        assertEq(address(this), token.owner());
        vm.expectRevert(Ownable.Unauthorized.selector);
        token.mint(alice, 1);
    }

    function test_revoke_ap_blocks_mint() public {
        token.revokeRoles(ap, KerbRoles.AP);
        vm.prank(ap);
        vm.expectRevert(Ownable.Unauthorized.selector);
        token.mint(alice, 1);
    }

    function test_zero_share_mint_and_redeem_revert() public {
        vm.prank(ap);
        vm.expectRevert(PsxTracker.ZeroShares.selector);
        token.mint(alice, 0);

        vm.prank(ap);
        token.mint(alice, 1 * ONE);

        vm.prank(ap);
        vm.expectRevert(PsxTracker.ZeroShares.selector);
        token.redeem(alice, 0);
    }

    /* ----------------------- permissionless transfer ------------------- */

    function test_secondary_transfer_is_permissionless() public {
        vm.prank(ap);
        token.mint(alice, 100 * ONE);

        // alice has no roles, yet can move tokens freely.
        assertEq(token.rolesOf(alice), 0);
        vm.prank(alice);
        assertTrue(token.transfer(bob, 30 * ONE));

        assertEq(token.balanceOf(alice), 70 * ONE);
        assertEq(token.balanceOf(bob), 30 * ONE);
        assertEq(token.totalSupply(), 100 * ONE);

        // and transferFrom via allowance
        vm.prank(alice);
        token.approve(bob, 20 * ONE);
        assertEq(token.allowance(alice, bob), 20 * ONE);

        vm.prank(bob);
        assertTrue(token.transferFrom(alice, bob, 20 * ONE));
        assertEq(token.balanceOf(alice), 50 * ONE);
        assertEq(token.balanceOf(bob), 50 * ONE);
        assertEq(token.allowance(alice, bob), 0);
    }

    function test_transfer_more_than_balance_reverts() public {
        vm.prank(ap);
        token.mint(alice, 10 * ONE);

        vm.prank(alice);
        vm.expectRevert(ERC20.InsufficientBalance.selector);
        token.transfer(bob, 11 * ONE);
    }

    /* ------------------------ proof-of-reserve ------------------------- */

    function test_mint_bounded_by_attested_reserve() public {
        token.setAttestedReserve(100 * ONE);

        vm.prank(ap);
        token.mint(alice, 80 * ONE);

        vm.prank(ap);
        token.mint(alice, 20 * ONE); // exactly at the cap

        assertEq(token.totalSupply(), 100 * ONE);

        vm.prank(ap);
        vm.expectRevert(PsxTracker.ReserveExceeded.selector);
        token.mint(alice, 1);
    }

    function test_mint_reverts_when_reserve_below_existing_supply() public {
        vm.prank(ap);
        token.mint(alice, 100 * ONE);

        token.setAttestedReserve(99 * ONE); // under-collateralized attestation
        vm.prank(ap);
        vm.expectRevert(PsxTracker.ReserveExceeded.selector);
        token.mint(bob, 1);
    }

    function test_reserve_is_updater_or_owner_only() public {
        vm.prank(updater);
        token.setAttestedReserve(500 * ONE);
        assertEq(token.attestedReserve(), 500 * ONE);

        token.setAttestedReserve(600 * ONE);

        vm.prank(stranger);
        vm.expectRevert(Ownable.Unauthorized.selector);
        token.setAttestedReserve(700 * ONE);
    }

    /* -------------------------- dividend rebase ------------------------ */

    function test_dividend_rebase_scales_balances_and_supply() public {
        vm.prank(ap);
        token.mint(alice, 1_000 * ONE);

        vm.prank(updater);
        token.distributeDividend(500); // 5%

        assertEq(token.multiplier(), 1.05e18);
        assertEq(token.balanceOf(alice), 1_050 * ONE);
        assertEq(token.totalSupply(), 1_050 * ONE);
        // Internal accounting is unchanged: 1_000 raw shares.
        assertEq(token.rawBalanceOf(alice), 1_000 * ONE);
        assertEq(token.rawTotalSupply(), 1_000 * ONE);
    }

    function test_transfers_after_rebase_net_out() public {
        vm.prank(ap);
        token.mint(alice, 1_000 * ONE);
        token.distributeDividend(500);

        uint256 supplyBefore = token.totalSupply();
        uint256 aliceBefore = token.balanceOf(alice);

        vm.prank(alice);
        token.transfer(bob, 200 * ONE);

        uint256 moved = aliceBefore - token.balanceOf(alice);
        assertApproxEqAbs(moved, 200 * ONE, 1);
        // Display amounts round down per account, so the receiver can show 1 wei less than the
        // sender lost; raw accounting conserves exactly.
        assertApproxEqAbs(token.balanceOf(bob), moved, 1);
        assertEq(
            token.rawBalanceOf(alice) + token.rawBalanceOf(bob),
            token.rawTotalSupply(),
            "raw shares conserve exactly"
        );
        assertEq(token.totalSupply(), supplyBefore, "transfer does not change supply");
    }

    function test_transferFrom_after_rebase_respects_displayed_allowance() public {
        vm.prank(ap);
        token.mint(alice, 1_000 * ONE);
        token.distributeDividend(250);

        vm.prank(alice);
        token.approve(bob, 100 * ONE);
        assertApproxEqAbs(token.allowance(alice, bob), 100 * ONE, 1);

        vm.prank(bob);
        token.transferFrom(alice, bob, 100 * ONE);

        assertApproxEqAbs(token.balanceOf(bob), 100 * ONE, 1);
        assertEq(token.allowance(alice, bob), 0);

        vm.prank(bob);
        vm.expectRevert();
        token.transferFrom(alice, bob, 1);
    }

    function test_mint_after_rebase_credits_displayed_shares() public {
        vm.prank(ap);
        token.mint(alice, 1_000 * ONE);
        token.distributeDividend(333); // 3.33%

        vm.prank(ap);
        token.mint(bob, 100 * ONE);

        assertApproxEqAbs(token.balanceOf(bob), 100 * ONE, 1);
        assertApproxEqAbs(token.totalSupply(), 1_133 * ONE + 3 * ONE / 10, 2);
    }

    function test_redeem_after_rebase_burns_displayed_amount() public {
        vm.prank(ap);
        token.mint(alice, 1_000 * ONE);
        token.distributeDividend(500);

        vm.prank(ap);
        token.redeem(alice, 50 * ONE);

        assertApproxEqAbs(token.balanceOf(alice), 1_000 * ONE, 1);
        assertApproxEqAbs(token.totalSupply(), 1_000 * ONE, 1);
    }

    function test_dividend_bps_bounded_and_authorized() public {
        vm.prank(updater);
        vm.expectRevert(PsxTracker.InvalidBps.selector);
        token.distributeDividend(0);

        vm.prank(updater);
        vm.expectRevert(PsxTracker.InvalidBps.selector);
        token.distributeDividend(BPS + 1);

        vm.prank(stranger);
        vm.expectRevert(Ownable.Unauthorized.selector);
        token.distributeDividend(100);

        vm.prank(updater);
        token.distributeDividend(BPS); // 100% is allowed by the bound
        assertEq(token.multiplier(), 2e18);
    }

    function test_dividend_cannot_break_reserve_coverage() public {
        vm.prank(ap);
        token.mint(alice, 1_000 * ONE);
        token.setAttestedReserve(1_000 * ONE); // exactly covered

        vm.prank(updater);
        vm.expectRevert(PsxTracker.ReserveExceeded.selector);
        token.distributeDividend(100);

        // Once the reinvested shares are attested, the rebase is allowed.
        token.setAttestedReserve(1_010 * ONE);
        vm.prank(updater);
        token.distributeDividend(100);
        assertApproxEqAbs(token.totalSupply(), 1_010 * ONE, 1);
        assertEq(token.totalSupply(), token.attestedReserve());
    }
}
