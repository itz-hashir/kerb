// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "solady/tokens/ERC20.sol";
import {ERC4626} from "solady/tokens/ERC4626.sol";
import {Ownable} from "solady/auth/Ownable.sol";

import {AdvancePool} from "../src/AdvancePool.sol";
import {KerbRoles} from "../src/interfaces/IKerb.sol";

/// @dev Minimal 6-decimal mintable ERC20 standing in for kPKR in these tests.
contract MockKPkr is ERC20 {
    function name() public pure override returns (string memory) {
        return "Kerb Pakistani Rupee";
    }

    function symbol() public pure override returns (string memory) {
        return "kPKR";
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract AdvancePoolTest is Test {
    MockKPkr internal kpkr;
    AdvancePool internal pool;

    address internal lender = makeAddr("lender");
    address internal lender2 = makeAddr("lender2");
    address internal freelancer = makeAddr("freelancer");
    address internal hook = makeAddr("batchFx");
    address internal updater = makeAddr("updater");

    uint256 internal constant ONE = 1e6; // 6-decimal unit
    uint256 internal constant DEPOSIT = 1_000_000 * ONE;

    function setUp() public {
        kpkr = new MockKPkr();
        pool = new AdvancePool(address(kpkr));
        pool.setHookCaller(hook);
        pool.grantRoles(updater, KerbRoles.UPDATER);

        kpkr.mint(lender, 2_000_000 * ONE);
        kpkr.mint(lender2, 2_000_000 * ONE);
        kpkr.mint(freelancer, 10_000 * ONE);

        _approve(lender, address(pool), type(uint256).max);
        _approve(lender2, address(pool), type(uint256).max);
    }

    /* ----------------------------- helpers ----------------------------- */

    function _deposit(address who, uint256 amount) internal returns (uint256 shares) {
        vm.prank(who);
        shares = pool.deposit(amount, who);
    }

    function _approve(address who, address spender, uint256 amount) internal {
        vm.prank(who);
        kpkr.approve(spender, amount);
    }

    /// @dev Lender seeds the vault, freelancer gets a credit line and draws 1_000 kPKR at 1%.
    function _openAdvance() internal {
        _deposit(lender, DEPOSIT);
        pool.setFeeBps(100);
        pool.setCreditLine(freelancer, 10_000 * ONE);
        vm.prank(freelancer);
        pool.drawAdvance(1_000 * ONE);
    }

    /* ------------------------------ ERC4626 ---------------------------- */

    function test_metadata() public view {
        assertEq(pool.asset(), address(kpkr));
        assertEq(pool.decimals(), 6);
        assertEq(pool.name(), "Kerb Advance Pool");
        assertEq(pool.symbol(), "kADV");
        assertEq(pool.totalAssets(), 0);
    }

    function test_deposit_and_withdraw() public {
        uint256 shares = _deposit(lender, 1_000 * ONE);
        assertEq(shares, 1_000 * ONE, "first deposit is 1:1");
        assertEq(pool.balanceOf(lender), 1_000 * ONE);
        assertEq(pool.totalAssets(), 1_000 * ONE);
        assertEq(pool.convertToAssets(shares), 1_000 * ONE);

        uint256 before = kpkr.balanceOf(lender);
        vm.prank(lender);
        uint256 burned = pool.withdraw(400 * ONE, lender, lender);
        assertEq(burned, 400 * ONE);
        assertEq(kpkr.balanceOf(lender) - before, 400 * ONE);
        assertEq(pool.balanceOf(lender), 600 * ONE);
        assertEq(pool.totalAssets(), 600 * ONE);
    }

    function test_redeem_all_shares() public {
        _deposit(lender, 1_000 * ONE);

        uint256 before = kpkr.balanceOf(lender);
        uint256 shares = pool.balanceOf(lender);
        vm.prank(lender);
        uint256 assets = pool.redeem(shares, lender, lender);

        assertEq(assets, 1_000 * ONE);
        assertEq(kpkr.balanceOf(lender) - before, 1_000 * ONE);
        assertEq(pool.balanceOf(lender), 0);
        assertEq(pool.totalSupply(), 0);
        assertEq(pool.totalAssets(), 0);
    }

    /* ---------------------------- drawAdvance -------------------------- */

    function test_draw_charges_fee_and_accrues_to_lenders() public {
        uint256 shares = _deposit(lender, DEPOSIT);
        pool.setFeeBps(100);
        pool.setCreditLine(freelancer, 10_000 * ONE);

        uint256 priceBefore = pool.convertToAssets(shares);
        uint256 freeBefore = kpkr.balanceOf(freelancer);

        vm.prank(freelancer);
        uint256 net = pool.drawAdvance(1_000 * ONE);

        assertEq(net, 990 * ONE, "1% fee withheld up front");
        assertEq(kpkr.balanceOf(freelancer) - freeBefore, 990 * ONE);
        assertEq(pool.outstanding(freelancer), 1_000 * ONE);
        assertEq(pool.totalOutstanding(), 1_000 * ONE);
        assertEq(pool.availableCredit(freelancer), 9_000 * ONE);
        // Cash fell by the net payout, but the gross receivable is booked: the fee is yield.
        assertEq(pool.totalAssets(), DEPOSIT + 10 * ONE);
        assertEq(pool.idleLiquidity(), DEPOSIT - 990 * ONE);

        uint256 priceAfter = pool.convertToAssets(shares);
        assertGt(priceAfter, priceBefore, "advance fee raises share price");
        assertApproxEqAbs(priceAfter - priceBefore, 10 * ONE, 1);
    }

    function test_draw_over_credit_line_reverts() public {
        _deposit(lender, 100 * ONE);
        pool.setFeeBps(0);
        pool.setCreditLine(freelancer, 500 * ONE);
        _deposit(lender, 1_000 * ONE);
        vm.prank(freelancer);
        pool.drawAdvance(500 * ONE);

        vm.prank(freelancer);
        vm.expectRevert(AdvancePool.CreditLineExceeded.selector);
        pool.drawAdvance(1);

        vm.prank(lender2);
        vm.expectRevert(AdvancePool.CreditLineExceeded.selector);
        pool.drawAdvance(1);
    }

    function test_draw_without_liquidity_reverts() public {
        _deposit(lender, 100 * ONE);
        pool.setFeeBps(0);
        pool.setCreditLine(freelancer, 1_000 * ONE);

        vm.prank(freelancer);
        vm.expectRevert(AdvancePool.InsufficientLiquidity.selector);
        pool.drawAdvance(101 * ONE);
    }

    function test_draw_zero_reverts() public {
        pool.setCreditLine(freelancer, 1 * ONE);
        vm.prank(freelancer);
        vm.expectRevert(AdvancePool.ZeroAmount.selector);
        pool.drawAdvance(0);
    }

    /* ------------------------------ onSettle --------------------------- */

    function test_onSettle_repays_advance_from_hook_caller() public {
        _openAdvance(); // 1_000 owed, freelancer received 990

        kpkr.mint(hook, 5_000 * ONE);
        _approve(hook, address(pool), type(uint256).max);

        vm.prank(hook);
        uint256 taken = pool.onSettle(freelancer, address(kpkr), 5_000 * ONE);

        assertEq(taken, 1_000 * ONE, "capped at outstanding");
        assertEq(pool.outstanding(freelancer), 0);
        assertEq(pool.totalOutstanding(), 0);
        assertEq(kpkr.balanceOf(hook), 4_000 * ONE);
        assertEq(pool.idleLiquidity(), DEPOSIT + 10 * ONE);
        assertEq(pool.totalAssets(), DEPOSIT + 10 * ONE);

        // With the receivable settled, lenders can exit at the accrued price.
        assertEq(pool.maxWithdraw(lender), pool.convertToAssets(pool.balanceOf(lender)));
        assertGt(pool.convertToAssets(pool.balanceOf(lender)), DEPOSIT);
    }

    function test_onSettle_partial_repay_and_allowance_cap() public {
        _openAdvance();

        kpkr.mint(hook, 1_000 * ONE);
        _approve(hook, address(pool), 400 * ONE);

        vm.prank(hook);
        uint256 taken = pool.onSettle(freelancer, address(kpkr), 1_000 * ONE);

        assertEq(taken, 400 * ONE, "bounded by BatchFX allowance");
        assertEq(pool.outstanding(freelancer), 600 * ONE);
        assertEq(pool.totalOutstanding(), 600 * ONE);
        assertEq(kpkr.balanceOf(hook), 600 * ONE);
    }

    function test_onSettle_rejects_non_hook_caller() public {
        _openAdvance();

        vm.prank(lender);
        vm.expectRevert(AdvancePool.NotHookCaller.selector);
        pool.onSettle(freelancer, address(kpkr), 1_000 * ONE);

        vm.prank(lender2);
        vm.expectRevert(AdvancePool.NotHookCaller.selector);
        pool.onSettle(freelancer, address(kpkr), 1);
    }

    function test_onSettle_ignores_non_kpkr_token() public {
        _openAdvance();

        kpkr.mint(hook, 1_000 * ONE);
        _approve(hook, address(pool), type(uint256).max);

        vm.prank(hook);
        uint256 taken = pool.onSettle(freelancer, address(0xDEAD), 1_000 * ONE);

        assertEq(taken, 0);
        assertEq(pool.outstanding(freelancer), 1_000 * ONE);
        assertEq(kpkr.balanceOf(hook), 1_000 * ONE);
    }

    function test_onSettle_zero_amount_is_noop() public {
        _openAdvance();

        vm.prank(hook);
        assertEq(pool.onSettle(freelancer, address(kpkr), 0), 0);
        assertEq(pool.outstanding(freelancer), 1_000 * ONE);
    }

    /* ------------------------------- repay ----------------------------- */

    function test_manual_repay_and_overpay_cap() public {
        _openAdvance();

        _approve(freelancer, address(pool), type(uint256).max);

        vm.prank(freelancer);
        uint256 paid = pool.repay(400 * ONE);
        assertEq(paid, 400 * ONE);
        assertEq(pool.outstanding(freelancer), 600 * ONE);
        assertEq(pool.totalOutstanding(), 600 * ONE);

        vm.prank(freelancer);
        paid = pool.repay(1_000 * ONE); // more than owed: only 600 is taken
        assertEq(paid, 600 * ONE);
        assertEq(pool.outstanding(freelancer), 0);
        assertEq(pool.totalOutstanding(), 0);

        vm.prank(freelancer);
        assertEq(pool.repay(1), 0, "nothing owed, nothing taken");

        vm.prank(freelancer);
        vm.expectRevert(AdvancePool.ZeroAmount.selector);
        pool.repay(0);
    }

    /* ------------------------- liquidity limits ------------------------ */

    function test_withdrawals_capped_by_idle_liquidity() public {
        _deposit(lender, 1_000 * ONE);
        pool.setFeeBps(0);
        pool.setCreditLine(freelancer, 900 * ONE);
        vm.prank(freelancer);
        pool.drawAdvance(900 * ONE);

        assertEq(pool.idleLiquidity(), 100 * ONE);
        assertEq(pool.totalAssets(), 1_000 * ONE);
        assertEq(pool.maxWithdraw(lender), 100 * ONE);
        assertLt(pool.maxRedeem(lender), pool.balanceOf(lender));

        vm.prank(lender);
        vm.expectRevert(ERC4626.WithdrawMoreThanMax.selector);
        pool.withdraw(101 * ONE, lender, lender);

        vm.prank(lender);
        pool.withdraw(100 * ONE, lender, lender);
        assertEq(pool.idleLiquidity(), 0);
        assertEq(pool.balanceOf(lender), 900 * ONE);

        // Repayment restores withdrawability for the remaining shares.
        _approve(freelancer, address(pool), type(uint256).max);
        vm.prank(freelancer);
        pool.repay(900 * ONE);

        uint256 remaining = pool.balanceOf(lender);
        vm.prank(lender);
        uint256 assets = pool.redeem(remaining, lender, lender);
        assertEq(assets, 900 * ONE);
        assertEq(pool.totalAssets(), 0);
    }

    function test_new_lender_enters_at_post_fee_price() public {
        _openAdvance(); // share price is now > 1

        uint256 shares = _deposit(lender2, 1_000 * ONE);
        assertLt(shares, 1_000 * ONE, "enters below par because of accrued yield");
        assertApproxEqAbs(pool.convertToAssets(shares), 1_000 * ONE, 2);
    }

    /* ------------------------------ admin ------------------------------ */

    function test_fee_bps_bounded_and_owner_only() public {
        pool.setFeeBps(1_000);
        assertEq(pool.feeBps(), 1_000);

        vm.expectRevert(AdvancePool.FeeTooHigh.selector);
        pool.setFeeBps(1_001);

        vm.prank(lender);
        vm.expectRevert(Ownable.Unauthorized.selector);
        pool.setFeeBps(1);
    }

    function test_credit_line_updater_or_owner_only() public {
        vm.prank(updater);
        pool.setCreditLine(freelancer, 42 * ONE);
        assertEq(pool.creditLine(freelancer), 42 * ONE);

        pool.setCreditLine(freelancer, 43 * ONE);

        vm.prank(lender);
        vm.expectRevert(Ownable.Unauthorized.selector);
        pool.setCreditLine(freelancer, 44 * ONE);
    }

    function test_hook_caller_owner_only() public {
        assertEq(pool.hookCaller(), hook);

        vm.prank(lender);
        vm.expectRevert(Ownable.Unauthorized.selector);
        pool.setHookCaller(lender);

        pool.setHookCaller(lender2);
        assertEq(pool.hookCaller(), lender2);
    }
}
