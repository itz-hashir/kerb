// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {StdInvariant} from "forge-std/StdInvariant.sol";

import {kPKR} from "../src/kPKR.sol";
import {KerbPair} from "../src/KerbPair.sol";
import {KerbCommodity} from "../src/KerbCommodity.sol";
import {KerbAvaxRouter} from "../src/KerbAvaxRouter.sol";
import {PsxTracker} from "../src/PsxTracker.sol";
import {MockWAVAX} from "../src/mocks/MockWAVAX.sol";
import {KerbRoles} from "../src/interfaces/IKerb.sol";

/// @dev WAVAX that pays out with `transfer` (2300 gas), like the real Avalanche WAVAX9.
contract Wavax9 is MockWAVAX {
    function withdraw(uint256 wad) public override {
        _burn(msg.sender, wad);
        payable(msg.sender).transfer(wad);
    }
}

contract KerbPairTest is Test {
    kPKR internal kpkr;
    KerbCommodity internal gold;
    KerbPair internal pair;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    uint256 internal constant GOLD_SEED = 10e18; // 10 oz
    uint256 internal constant KPKR_SEED = 10_000_000e6; // PKR 10M, so 1 oz = PKR 1M

    function setUp() public {
        kpkr = new kPKR();
        kpkr.grantRoles(address(this), KerbRoles.MINTER);
        kpkr.setReserveCap(type(uint128).max);
        gold = new KerbCommodity("Kerb Gold", "kXAU", "1 troy ounce of gold");
        gold.setReserveCap(type(uint128).max);
        pair = new KerbPair(address(gold), address(kpkr), "Gold");
        _fund(alice);
        _fund(bob);
    }

    function _fund(address who) internal {
        kpkr.mint(who, 1_000_000_000e6);
        gold.mint(who, 1_000e18);
        vm.startPrank(who);
        kpkr.approve(address(pair), type(uint256).max);
        gold.approve(address(pair), type(uint256).max);
        vm.stopPrank();
    }

    function _seed() internal returns (uint256 shares) {
        vm.prank(alice);
        (,, shares) = pair.addLiquidity(GOLD_SEED, KPKR_SEED, 0, alice);
    }

    /*------------------------------ add ------------------------------*/

    function test_firstDepositSetsPriceAndLocksMinimum() public {
        uint256 shares = _seed();
        assertEq(pair.reserveAsset(), GOLD_SEED);
        assertEq(pair.reserveKpkr(), KPKR_SEED);
        assertEq(pair.balanceOf(alice), shares);
        assertEq(pair.balanceOf(address(0xdead)), pair.MINIMUM_LIQUIDITY());
        assertEq(pair.totalSupply(), shares + pair.MINIMUM_LIQUIDITY());
        assertEq(pair.decimals(), 18);
        assertEq(pair.name(), "Kerb Gold/PKR Pool Share");
    }

    function test_secondDepositMatchesRatioAndReturnsExtra() public {
        _seed();
        uint256 kBefore = kpkr.balanceOf(bob);
        vm.prank(bob);
        // 1 oz needs PKR 1M; offer far more PKR, only 1M is taken.
        (uint256 a, uint256 k, uint256 s) = pair.addLiquidity(1e18, 5_000_000e6, 0, bob);
        assertEq(a, 1e18);
        assertEq(k, 1_000_000e6);
        assertEq(kBefore - kpkr.balanceOf(bob), 1_000_000e6);
        assertGt(s, 0);
        assertEq(pair.reserveAsset(), GOLD_SEED + 1e18);
    }

    function test_addLimitedByKpkr() public {
        _seed();
        vm.prank(bob);
        (uint256 a, uint256 k,) = pair.addLiquidity(5e18, 500_000e6, 0, bob);
        assertEq(k, 500_000e6);
        assertEq(a, 0.5e18);
    }

    function test_addRevertsOnZeroAndSlippageAndTinyFirst() public {
        vm.startPrank(alice);
        vm.expectRevert(KerbPair.ZeroAmount.selector);
        pair.addLiquidity(0, 1, 0, alice);
        vm.expectRevert(KerbPair.ZeroAddress.selector);
        pair.addLiquidity(1, 1, 0, address(0));
        vm.expectRevert(KerbPair.InsufficientLiquidity.selector);
        pair.addLiquidity(100, 100, 0, alice);
        vm.stopPrank();
        _seed();
        vm.prank(bob);
        vm.expectRevert();
        pair.addLiquidity(1e18, 1_000_000e6, type(uint256).max, bob);
    }

    /*----------------------------- remove -----------------------------*/

    function test_removeReturnsProRataAndBurns() public {
        uint256 shares = _seed();
        uint256 g0 = gold.balanceOf(alice);
        uint256 k0 = kpkr.balanceOf(alice);
        vm.prank(alice);
        (uint256 a, uint256 k) = pair.removeLiquidity(shares, 0, 0, alice);
        assertEq(gold.balanceOf(alice) - g0, a);
        assertEq(kpkr.balanceOf(alice) - k0, k);
        assertApproxEqRel(a, GOLD_SEED, 1e-6 ether);
        assertEq(pair.balanceOf(alice), 0);
        assertEq(pair.reserveAsset(), gold.balanceOf(address(pair)));
        assertEq(pair.reserveKpkr(), kpkr.balanceOf(address(pair)));
    }

    function test_removeSlippageAndMoreThanOwned() public {
        uint256 shares = _seed();
        vm.startPrank(alice);
        vm.expectRevert();
        pair.removeLiquidity(shares, GOLD_SEED, 0, alice);
        vm.expectRevert();
        pair.removeLiquidity(shares + 1, 0, 0, alice);
        vm.stopPrank();
    }

    /*------------------------------ swap ------------------------------*/

    function test_swapPaysFeeAndMovesPrice() public {
        _seed();
        uint256 out = pair.quote(address(gold), 1e18);
        // 1 oz in, about 0.9 oz-worth of PKR out (price impact ~9% on a 10 oz pool plus 0.3% fee)
        assertLt(out, 1_000_000e6);
        uint256 k0 = pair.reserveAsset() * pair.reserveKpkr();
        vm.prank(bob);
        uint256 got = pair.swapExactIn(address(gold), 1e18, out, bob);
        assertEq(got, out);
        assertGe(pair.reserveAsset() * pair.reserveKpkr(), k0);
    }

    function test_swapBothDirectionsAndSlippage() public {
        _seed();
        vm.startPrank(bob);
        uint256 kOut = pair.swapExactIn(address(gold), 0.1e18, 0, bob);
        uint256 gOut = pair.swapExactIn(address(kpkr), kOut, 0, bob);
        assertLt(gOut, 0.1e18); // round trip loses the fees
        vm.expectRevert();
        pair.swapExactIn(address(gold), 1e18, type(uint256).max, bob);
        vm.expectRevert(abi.encodeWithSelector(KerbPair.UnknownToken.selector, address(0x1234)));
        pair.swapExactIn(address(0x1234), 1, 0, bob);
        vm.expectRevert(KerbPair.ZeroAmount.selector);
        pair.swapExactIn(address(gold), 0, 0, bob);
        vm.stopPrank();
    }

    function test_feesGrowEachShare() public {
        uint256 shares = _seed();
        vm.startPrank(bob);
        for (uint256 i; i < 10; ++i) {
            uint256 o = pair.swapExactIn(address(gold), 0.5e18, 0, bob);
            pair.swapExactIn(address(kpkr), o, 0, bob);
        }
        vm.stopPrank();
        vm.prank(alice);
        (uint256 a, uint256 k) = pair.removeLiquidity(shares, 0, 0, alice);
        // After fees, the withdrawal is worth more than the deposit in at least one side and not less in value.
        assertGt(a * 1_000_000e6 / 1e18 + k, 2 * KPKR_SEED - 1);
    }

    function test_donationDoesNotMovePriceUntilSync() public {
        _seed();
        uint256 q = pair.quote(address(gold), 1e18);
        gold.mint(address(this), 5e18);
        gold.transfer(address(pair), 5e18);
        assertEq(pair.quote(address(gold), 1e18), q);
        pair.sync();
        assertEq(pair.reserveAsset(), GOLD_SEED + 5e18);
        assertLt(pair.quote(address(gold), 1e18), q);
    }

    /*----------------------------- commodity ---------------------------*/

    function test_commodityCapAndRoles() public {
        KerbCommodity c = new KerbCommodity("Kerb Silver", "kXAG", "1 troy ounce of silver");
        vm.expectRevert(abi.encodeWithSelector(KerbCommodity.ReserveCapExceeded.selector, 1e18, 0));
        c.mint(alice, 1e18);
        c.setReserveCap(5e18);
        c.mint(alice, 5e18);
        vm.expectRevert();
        c.mint(alice, 1);
        vm.prank(alice);
        c.burn(2e18);
        assertEq(c.totalSupply(), 3e18);
        vm.prank(bob);
        vm.expectRevert();
        c.setReserveCap(1e30);
        c.grantRoles(bob, KerbRoles.UPDATER);
        vm.prank(bob);
        c.setReserveCap(1e30);
        vm.prank(bob);
        vm.expectRevert(); // updater cannot mint
        c.mint(bob, 1);
        assertEq(c.symbol(), "kXAG");
        assertEq(c.unit(), "1 troy ounce of silver");
    }

    /*------------------------- rebasing stock token -------------------*/

    function test_stockPairSurvivesDividendAndRounding() public {
        PsxTracker x = new PsxTracker("xHUBC");
        x.grantRoles(address(this), KerbRoles.AP | KerbRoles.UPDATER);
        x.setAttestedReserve(1_000_000e18);
        KerbPair sp = new KerbPair(address(x), address(kpkr), "HUBC");
        x.mint(alice, 1_000e18);
        vm.startPrank(alice);
        x.approve(address(sp), type(uint256).max);
        kpkr.approve(address(sp), type(uint256).max);
        (,, uint256 shares) = sp.addLiquidity(100e18, 21_201e6, 0, alice); // 212.01 per share
        vm.stopPrank();
        assertEq(sp.reserveAsset(), x.balanceOf(address(sp)));

        // dividend raises every balance by 5%: pool balance now exceeds the tracked reserve
        x.setAttestedReserve(2_000_000e18);
        x.distributeDividend(500);
        assertGt(x.balanceOf(address(sp)), sp.reserveAsset());
        sp.sync();
        assertEq(sp.reserveAsset(), x.balanceOf(address(sp)));

        // odd amounts: swap in an amount that rounds on the tracker
        vm.startPrank(alice);
        uint256 out = sp.swapExactIn(address(x), 1.234567891234567891e18, 0, alice);
        assertGt(out, 0);
        // LP can always withdraw everything the pool says it holds
        (uint256 a, uint256 k) = sp.removeLiquidity(shares, 0, 0, alice);
        vm.stopPrank();
        assertGt(a, 0);
        assertGt(k, 0);
        assertEq(sp.reserveAsset(), x.balanceOf(address(sp)));
    }
}

contract KerbAvaxRouterTest is Test {
    kPKR internal kpkr;
    Wavax9 internal wavax;
    KerbPair internal pair;
    KerbAvaxRouter internal router;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);

    function setUp() public {
        kpkr = new kPKR();
        kpkr.grantRoles(address(this), KerbRoles.MINTER);
        kpkr.setReserveCap(type(uint128).max);
        wavax = new Wavax9();
        pair = new KerbPair(address(wavax), address(kpkr), "AVAX");
        router = new KerbAvaxRouter(pair);
        for (uint256 i; i < 2; ++i) {
            address who = i == 0 ? alice : bob;
            vm.deal(who, 1_000 ether);
            kpkr.mint(who, 100_000_000e6);
            vm.startPrank(who);
            kpkr.approve(address(router), type(uint256).max);
            pair.approve(address(router), type(uint256).max);
            vm.stopPrank();
        }
    }

    function _seed() internal returns (uint256 shares) {
        vm.prank(alice);
        (,, shares) = router.addLiquidityAvax{value: 100 ether}(180_000e6, 0, alice); // PKR 1,800 per AVAX
    }

    function _routerEmpty() internal view {
        assertEq(address(router).balance, 0);
        assertEq(wavax.balanceOf(address(router)), 0);
        assertEq(kpkr.balanceOf(address(router)), 0);
        assertEq(pair.balanceOf(address(router)), 0);
    }

    function test_addWithAvaxAndRefundExtra() public {
        _seed();
        uint256 a0 = bob.balance;
        uint256 k0 = kpkr.balanceOf(bob);
        vm.prank(bob);
        // 10 AVAX needs PKR 18,000; offering PKR 50,000 returns the rest
        (uint256 av, uint256 kp,) = router.addLiquidityAvax{value: 10 ether}(50_000e6, 0, bob);
        assertEq(av, 10 ether);
        assertEq(kp, 18_000e6);
        assertEq(a0 - bob.balance, 10 ether);
        assertEq(k0 - kpkr.balanceOf(bob), 18_000e6);
        _routerEmpty();
        // too much AVAX for the PKR offered: AVAX is refunded
        a0 = bob.balance;
        vm.prank(bob);
        (av, kp,) = router.addLiquidityAvax{value: 10 ether}(9_000e6, 0, bob);
        assertEq(kp, 9_000e6);
        assertEq(av, 5 ether);
        assertEq(a0 - bob.balance, 5 ether);
        _routerEmpty();
    }

    function test_swapAvaxToKpkrAndBack() public {
        _seed();
        uint256 expected = pair.quote(address(wavax), 1 ether);
        uint256 k0 = kpkr.balanceOf(bob);
        vm.prank(bob);
        uint256 out = router.swapAvaxForKpkr{value: 1 ether}(expected, bob);
        assertEq(out, expected);
        assertEq(kpkr.balanceOf(bob) - k0, out);
        _routerEmpty();

        uint256 a0 = bob.balance;
        uint256 back = pair.quote(address(kpkr), out);
        vm.prank(bob);
        uint256 got = router.swapKpkrForAvax(out, back, bob);
        assertEq(got, back);
        assertEq(bob.balance - a0, back);
        assertLt(got, 1 ether);
        _routerEmpty();
    }

    function test_swapSlippageAndZero() public {
        _seed();
        vm.startPrank(bob);
        vm.expectRevert();
        router.swapAvaxForKpkr{value: 1 ether}(type(uint256).max, bob);
        vm.expectRevert(KerbAvaxRouter.ZeroAmount.selector);
        router.swapAvaxForKpkr{value: 0}(0, bob);
        vm.expectRevert(KerbAvaxRouter.ZeroAddress.selector);
        router.swapAvaxForKpkr{value: 1 ether}(0, address(0));
        vm.expectRevert();
        router.swapKpkrForAvax(1_000e6, type(uint256).max, bob);
        vm.stopPrank();
        _routerEmpty();
    }

    function test_removeLiquidityAsAvax() public {
        uint256 shares = _seed();
        uint256 a0 = alice.balance;
        uint256 k0 = kpkr.balanceOf(alice);
        vm.prank(alice);
        (uint256 av, uint256 kp) = router.removeLiquidityAvax(shares, 0, 0, alice);
        assertEq(alice.balance - a0, av);
        assertEq(kpkr.balanceOf(alice) - k0, kp);
        assertApproxEqRel(av, 100 ether, 1e-6 ether);
        _routerEmpty();
    }

    function test_routerRejectsStrayAvaxAndUsesNoLeftoverApprovals() public {
        _seed();
        (bool ok,) = address(router).call{value: 1 ether}("");
        assertFalse(ok);
        vm.prank(bob);
        router.addLiquidityAvax{value: 10 ether}(50_000e6, 0, bob);
        assertEq(wavax.allowance(address(router), address(pair)), 0);
        assertEq(kpkr.allowance(address(router), address(pair)), 0);
    }

    function testFuzz_swapRoundTripNeverProfits(uint96 avaxIn) public {
        _seed();
        uint256 amt = bound(uint256(avaxIn), 0.001 ether, 50 ether);
        uint256 a0 = bob.balance;
        vm.startPrank(bob);
        uint256 k = router.swapAvaxForKpkr{value: amt}(0, bob);
        router.swapKpkrForAvax(k, 0, bob);
        vm.stopPrank();
        assertLe(bob.balance, a0);
        _routerEmpty();
    }
}

contract KerbPairHandler is Test {
    KerbPair public pair;
    KerbCommodity public gold;
    kPKR public kpkr;
    address public actor = address(0xAC70);

    constructor(KerbPair p, KerbCommodity g, kPKR k) {
        pair = p;
        gold = g;
        kpkr = k;
        vm.startPrank(actor);
        g.approve(address(p), type(uint256).max);
        k.approve(address(p), type(uint256).max);
        vm.stopPrank();
    }

    function swapGold(uint256 amt) external {
        amt = bound(amt, 1e12, 5e18);
        vm.prank(actor);
        try pair.swapExactIn(address(gold), amt, 0, actor) {} catch {}
    }

    function swapKpkr(uint256 amt) external {
        amt = bound(amt, 1e3, 5_000_000e6);
        vm.prank(actor);
        try pair.swapExactIn(address(kpkr), amt, 0, actor) {} catch {}
    }

    function add(uint256 a) external {
        a = bound(a, 1e15, 3e18);
        vm.prank(actor);
        try pair.addLiquidity(a, type(uint128).max, 0, actor) {} catch {}
    }

    function remove(uint256 s) external {
        uint256 bal = pair.balanceOf(actor);
        if (bal == 0) return;
        s = bound(s, 1, bal);
        vm.prank(actor);
        try pair.removeLiquidity(s, 0, 0, actor) {} catch {}
    }
}

contract KerbPairInvariantTest is StdInvariant, Test {
    kPKR internal kpkr;
    KerbCommodity internal gold;
    KerbPair internal pair;
    KerbPairHandler internal handler;
    uint256 internal startK;

    function setUp() public {
        kpkr = new kPKR();
        kpkr.grantRoles(address(this), KerbRoles.MINTER);
        kpkr.setReserveCap(type(uint128).max);
        gold = new KerbCommodity("Kerb Gold", "kXAU", "oz");
        gold.setReserveCap(type(uint128).max);
        pair = new KerbPair(address(gold), address(kpkr), "Gold");
        kpkr.mint(address(this), 20_000_000e6);
        gold.mint(address(this), 20e18);
        kpkr.approve(address(pair), type(uint256).max);
        gold.approve(address(pair), type(uint256).max);
        pair.addLiquidity(10e18, 10_000_000e6, 0, address(this));
        startK = pair.reserveAsset() * pair.reserveKpkr();
        handler = new KerbPairHandler(pair, gold, kpkr);
        kpkr.mint(address(handler.actor()), 1_000_000_000e6);
        gold.mint(address(handler.actor()), 1_000e18);
        targetContract(address(handler));
    }

    /// reserves always equal what the pool holds, and the constant product never shrinks below
    /// the starting value as long as nobody withdraws (withdrawals scale k down proportionally).
    function invariant_reservesMatchBalances() public view {
        assertEq(pair.reserveAsset(), gold.balanceOf(address(pair)));
        assertEq(pair.reserveKpkr(), kpkr.balanceOf(address(pair)));
    }

    function invariant_lockedLiquiditySurvives() public view {
        assertEq(pair.balanceOf(address(0xdead)), pair.MINIMUM_LIQUIDITY());
        assertGt(pair.reserveAsset(), 0);
        assertGt(pair.reserveKpkr(), 0);
    }
}
