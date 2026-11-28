// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";

import {kPKR} from "../src/kPKR.sol";
import {MockUSDT} from "../src/mocks/MockUSDT.sol";
import {KerbPool} from "../src/KerbPool.sol";
import {KerbRoles} from "../src/interfaces/IKerb.sol";

contract KerbPoolTest is Test {
    kPKR internal kpkr;
    MockUSDT internal usdt;
    KerbPool internal pool;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal carol = address(0xCA201);

    uint256 internal constant START_K = 2_764_200e6; // 2.7642M kPKR
    uint256 internal constant START_U = 10_000e6; // 10k USDT -> 276.42 PKR per $1

    function setUp() public {
        kpkr = new kPKR();
        kpkr.grantRoles(address(this), KerbRoles.MINTER);
        kpkr.setReserveCap(type(uint128).max);
        usdt = new MockUSDT();
        pool = new KerbPool(address(kpkr), address(usdt));

        _fund(alice, 10_000_000e6, 100_000e6);
        _fund(bob, 10_000_000e6, 100_000e6);
        _fund(carol, 10_000_000e6, 100_000e6);
    }

    function _fund(address who, uint256 k, uint256 u) internal {
        kpkr.mint(who, k);
        usdt.mint(who, u);
        vm.startPrank(who);
        kpkr.approve(address(pool), type(uint256).max);
        usdt.approve(address(pool), type(uint256).max);
        vm.stopPrank();
    }

    function _seed() internal returns (uint256 shares) {
        vm.prank(alice);
        (,, shares) = pool.addLiquidity(START_K, START_U, 0, alice);
    }

    /*---------------------------- first deposit ----------------------------*/

    function test_firstDepositSetsPriceAndLocksMinimum() public {
        uint256 shares = _seed();
        assertEq(pool.reserveKpkr(), START_K);
        assertEq(pool.reserveUsdt(), START_U);
        assertEq(pool.balanceOf(alice), shares);
        assertEq(pool.balanceOf(address(0xdead)), pool.MINIMUM_LIQUIDITY());
        assertEq(pool.totalSupply(), shares + pool.MINIMUM_LIQUIDITY());
    }

    function test_firstDepositTooSmallReverts() public {
        vm.prank(alice);
        vm.expectRevert(KerbPool.InsufficientLiquidity.selector);
        pool.addLiquidity(1_000, 1_000, 0, alice);
    }

    function test_zeroAmountsRevert() public {
        vm.startPrank(alice);
        vm.expectRevert(KerbPool.ZeroAmount.selector);
        pool.addLiquidity(0, 1, 0, alice);
        vm.expectRevert(KerbPool.ZeroAmount.selector);
        pool.addLiquidity(1, 0, 0, alice);
        vm.expectRevert(KerbPool.ZeroAddress.selector);
        pool.addLiquidity(1, 1, 0, address(0));
        vm.stopPrank();
    }

    /*------------------------------ later deposits -------------------------*/

    function test_secondDepositUsesRatioAndKeepsTheRest() public {
        _seed();
        uint256 kBefore = kpkr.balanceOf(bob);
        uint256 uBefore = usdt.balanceOf(bob);
        // offers far too much USDT: only the matching amount is pulled
        vm.prank(bob);
        (uint256 kUsed, uint256 uUsed, uint256 shares) = pool.addLiquidity(276_420e6, 50_000e6, 0, bob);
        assertEq(kUsed, 276_420e6);
        assertEq(uUsed, 1_000e6);
        assertEq(kBefore - kpkr.balanceOf(bob), kUsed);
        assertEq(uBefore - usdt.balanceOf(bob), uUsed);
        assertGt(shares, 0);
    }

    function test_secondDepositLimitedByKpkrSide() public {
        _seed();
        vm.prank(bob);
        (uint256 kUsed, uint256 uUsed,) = pool.addLiquidity(5_000_000e6, 500e6, 0, bob);
        assertEq(uUsed, 500e6);
        assertApproxEqAbs(kUsed, 138_210e6, 1);
    }

    function test_addLiquiditySlippageReverts() public {
        _seed();
        vm.prank(bob);
        vm.expectRevert();
        pool.addLiquidity(276_420e6, 1_000e6, type(uint256).max, bob);
    }

    /*----------------------------------- swap ------------------------------*/

    function test_swapUsdtForKpkrMatchesQuoteAndTakesFee() public {
        _seed();
        uint256 amountIn = 100e6;
        uint256 expected = pool.quote(address(usdt), amountIn);
        // 0.3% fee: output must be below the fee-free price
        assertLt(expected, amountIn * START_K / START_U);

        uint256 before = kpkr.balanceOf(bob);
        vm.prank(bob);
        uint256 out = pool.swapExactIn(address(usdt), amountIn, expected, bob);
        assertEq(out, expected);
        assertEq(kpkr.balanceOf(bob) - before, out);
        assertEq(pool.reserveUsdt(), START_U + amountIn);
        assertEq(pool.reserveKpkr(), START_K - out);
        assertGe(pool.reserveKpkr() * pool.reserveUsdt(), START_K * START_U);
    }

    function test_swapKpkrForUsdt() public {
        _seed();
        uint256 expected = pool.quote(address(kpkr), 27_642e6);
        vm.prank(bob);
        uint256 out = pool.swapExactIn(address(kpkr), 27_642e6, expected, carol);
        assertEq(usdt.balanceOf(carol) - 100_000e6, out);
        assertApproxEqRel(out, 99.7e6 * 100 / 100, 0.01e18); // about $99 after fee and price impact
    }

    function test_swapSlippageReverts() public {
        _seed();
        uint256 expected = pool.quote(address(usdt), 100e6);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(KerbPool.Slippage.selector, expected, expected + 1));
        pool.swapExactIn(address(usdt), 100e6, expected + 1, bob);
    }

    function test_swapUnknownTokenAndZero() public {
        _seed();
        vm.startPrank(bob);
        vm.expectRevert(abi.encodeWithSelector(KerbPool.UnknownToken.selector, address(0x1234)));
        pool.swapExactIn(address(0x1234), 1e6, 0, bob);
        vm.expectRevert(KerbPool.ZeroAmount.selector);
        pool.swapExactIn(address(usdt), 0, 0, bob);
        vm.expectRevert(KerbPool.ZeroAddress.selector);
        pool.swapExactIn(address(usdt), 1e6, 0, address(0));
        vm.stopPrank();
    }

    function test_swapOnEmptyPoolReverts() public {
        vm.prank(bob);
        vm.expectRevert(KerbPool.InsufficientLiquidity.selector);
        pool.swapExactIn(address(usdt), 1e6, 0, bob);
    }

    function test_donationDoesNotMovePrice() public {
        _seed();
        uint256 q0 = pool.quote(address(usdt), 100e6);
        vm.prank(bob);
        usdt.transfer(address(pool), 50_000e6); // straight to the contract
        assertEq(pool.quote(address(usdt), 100e6), q0);
    }

    /*------------------------------- remove --------------------------------*/

    function test_removeAllReturnsDepositMinusDustWhenNoTrades() public {
        uint256 shares = _seed();
        uint256 k0 = kpkr.balanceOf(alice);
        uint256 u0 = usdt.balanceOf(alice);
        vm.prank(alice);
        (uint256 kOut, uint256 uOut) = pool.removeLiquidity(shares, 0, 0, alice);
        assertEq(kpkr.balanceOf(alice) - k0, kOut);
        assertEq(usdt.balanceOf(alice) - u0, uOut);
        assertApproxEqAbs(kOut, START_K, START_K / 1_000_000);
        assertApproxEqAbs(uOut, START_U, START_U / 1_000_000);
        assertEq(pool.balanceOf(alice), 0);
    }

    function test_feesGrowProviderShare() public {
        uint256 shares = _seed();
        // 40 round trips of $500
        for (uint256 i; i < 40; ++i) {
            vm.prank(bob);
            uint256 k = pool.swapExactIn(address(usdt), 500e6, 0, bob);
            vm.prank(bob);
            pool.swapExactIn(address(kpkr), k, 0, bob);
        }
        uint256 supply = pool.totalSupply();
        uint256 valueNow = shares * pool.reserveUsdt() / supply;
        uint256 valueThen = START_U * shares / (shares + pool.MINIMUM_LIQUIDITY());
        assertGt(valueNow, valueThen, "fees accrue to LPs");
    }

    function test_removeSlippageAndOverdraw() public {
        uint256 shares = _seed();
        vm.startPrank(alice);
        vm.expectRevert();
        pool.removeLiquidity(shares, START_K * 2, 0, alice);
        vm.expectRevert();
        pool.removeLiquidity(shares + 1, 0, 0, alice);
        vm.expectRevert(KerbPool.ZeroAmount.selector);
        pool.removeLiquidity(0, 0, 0, alice);
        vm.stopPrank();
    }

    function test_sharesAreTransferable() public {
        uint256 shares = _seed();
        vm.prank(alice);
        pool.transfer(carol, shares / 2);
        vm.prank(carol);
        (uint256 k, uint256 u) = pool.removeLiquidity(shares / 2, 0, 0, carol);
        assertGt(k, 0);
        assertGt(u, 0);
    }

    /*-------------------------------- fuzz ---------------------------------*/

    function testFuzz_swapNeverDecreasesK(uint256 amountIn, bool usdtIn) public {
        _seed();
        amountIn = bound(amountIn, 1e4, usdtIn ? 90_000e6 : 9_000_000e6);
        uint256 k0 = pool.reserveKpkr() * pool.reserveUsdt();
        vm.prank(bob);
        pool.swapExactIn(usdtIn ? address(usdt) : address(kpkr), amountIn, 0, bob);
        assertGe(pool.reserveKpkr() * pool.reserveUsdt(), k0);
    }

    function testFuzz_addThenRemoveNeverProfits(uint256 kIn, uint256 uIn) public {
        _seed();
        kIn = bound(kIn, 1_000e6, 5_000_000e6);
        uIn = bound(uIn, 10e6, 50_000e6);
        uint256 k0 = kpkr.balanceOf(bob);
        uint256 u0 = usdt.balanceOf(bob);
        vm.startPrank(bob);
        (,, uint256 shares) = pool.addLiquidity(kIn, uIn, 0, bob);
        pool.removeLiquidity(shares, 0, 0, bob);
        vm.stopPrank();
        assertLe(kpkr.balanceOf(bob), k0);
        assertLe(usdt.balanceOf(bob), u0);
    }
}

/// @dev Random walk of deposits, swaps and withdrawals; solvency and k must always hold.
contract PoolHandler is Test {
    kPKR public kpkr;
    MockUSDT public usdt;
    KerbPool public pool;
    address[3] internal actors = [address(0xA1), address(0xA2), address(0xA3)];
    uint256 public lastK;

    constructor(kPKR k_, MockUSDT u_, KerbPool p_) {
        kpkr = k_;
        usdt = u_;
        pool = p_;
    }

    function start() external {
        for (uint256 i; i < 3; ++i) {
            vm.startPrank(actors[i]);
            kpkr.approve(address(pool), type(uint256).max);
            usdt.approve(address(pool), type(uint256).max);
            vm.stopPrank();
        }
        vm.prank(actors[0]);
        pool.addLiquidity(2_764_200e6, 10_000e6, 0, actors[0]);
        lastK = pool.reserveKpkr() * pool.reserveUsdt();
    }

    function swap(uint256 who, uint256 amt, bool usdtIn) external {
        address a = actors[who % 3];
        amt = bound(amt, 1e4, usdtIn ? 5_000e6 : 1_000_000e6);
        uint256 kBefore = pool.reserveKpkr() * pool.reserveUsdt();
        vm.prank(a);
        try pool.swapExactIn(usdtIn ? address(usdt) : address(kpkr), amt, 0, a) {
            require(pool.reserveKpkr() * pool.reserveUsdt() >= kBefore, "k fell");
        } catch {}
    }

    function add(uint256 who, uint256 k, uint256 u) external {
        address a = actors[who % 3];
        k = bound(k, 1_000e6, 1_000_000e6);
        u = bound(u, 10e6, 5_000e6);
        vm.prank(a);
        try pool.addLiquidity(k, u, 0, a) {} catch {}
    }

    function remove(uint256 who, uint256 pct) external {
        address a = actors[who % 3];
        uint256 bal = pool.balanceOf(a);
        if (bal == 0) return;
        uint256 s = bal * bound(pct, 1, 100) / 100;
        vm.prank(a);
        try pool.removeLiquidity(s, 0, 0, a) {} catch {}
    }
}

contract KerbPoolInvariantTest is StdInvariant, Test {
    kPKR internal kpkr;
    MockUSDT internal usdt;
    KerbPool internal pool;
    PoolHandler internal handler;

    function setUp() public {
        kpkr = new kPKR();
        kpkr.grantRoles(address(this), KerbRoles.MINTER);
        kpkr.setReserveCap(type(uint128).max);
        usdt = new MockUSDT();
        pool = new KerbPool(address(kpkr), address(usdt));
        handler = new PoolHandler(kpkr, usdt, pool);
        address[3] memory who = [address(0xA1), address(0xA2), address(0xA3)];
        for (uint256 i; i < 3; ++i) {
            kpkr.mint(who[i], 100_000_000e6);
            usdt.mint(who[i], 1_000_000e6);
        }
        handler.start();
        targetContract(address(handler));
    }

    /// The pool always holds at least what it says it holds.
    function invariant_solvent() public view {
        assertGe(kpkr.balanceOf(address(pool)), pool.reserveKpkr());
        assertGe(usdt.balanceOf(address(pool)), pool.reserveUsdt());
    }

    /// Locked shares never leave, so supply is never zero after the first deposit.
    function invariant_minimumLiquidityLocked() public view {
        assertGe(pool.balanceOf(address(0xdead)), pool.MINIMUM_LIQUIDITY());
        assertGt(pool.totalSupply(), 0);
    }
}
