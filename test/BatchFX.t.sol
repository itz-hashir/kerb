// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BatchFX} from "../src/BatchFX.sol";
import {IAdvanceHook} from "../src/interfaces/IKerb.sol";
import {ERC20} from "solady/tokens/ERC20.sol";

contract MintableToken is ERC20 {
    string private _n;
    string private _s;
    uint8 private _d;

    constructor(string memory n_, string memory s_, uint8 d_) {
        _n = n_;
        _s = s_;
        _d = d_;
    }

    function name() public view override returns (string memory) {
        return _n;
    }

    function symbol() public view override returns (string memory) {
        return _s;
    }

    function decimals() public view override returns (uint8) {
        return _d;
    }

    function mint(address to, uint256 amt) external {
        _mint(to, amt);
    }
}

/// @dev Records the last onSettle call and takes a configurable cut of the output token.
contract RecordingHook is IAdvanceHook {
    address public lastUser;
    address public lastToken;
    uint256 public lastAmount;
    uint256 public takeAmount;

    function setTake(uint256 t) external {
        takeAmount = t;
    }

    function onSettle(address user, address token, uint256 amount) external returns (uint256 taken) {
        lastUser = user;
        lastToken = token;
        lastAmount = amount;
        taken = takeAmount > amount ? amount : takeAmount;
        if (taken != 0) {
            ERC20(token).transferFrom(msg.sender, address(this), taken);
        }
    }
}

contract RevertingHook is IAdvanceHook {
    function onSettle(address, address, uint256) external pure returns (uint256) {
        revert("nope");
    }
}

contract BatchFXTest is Test {
    BatchFX fx;
    MintableToken tokenA; // WAVAX-like, 18 dec
    MintableToken tokenB; // kPKR-like, 6 dec

    address owner = address(0xAB);
    address alice = address(0xA1);
    address bob = address(0xB2);
    address carol = address(0xC3);

    uint256 constant WAD = 1e18;
    uint64 constant DUR = 1 hours;

    function setUp() public {
        vm.prank(owner);
        fx = new BatchFX(owner);
        tokenA = new MintableToken("Wrapped AVAX", "WAVAX", 18);
        tokenB = new MintableToken("Kerb Rupee", "kPKR", 6);
        vm.prank(owner);
        fx.createMarket(address(tokenA), address(tokenB), DUR);
    }

    function _fund(address who, MintableToken t, uint256 amt) internal {
        t.mint(who, amt);
        vm.prank(who);
        t.approve(address(fx), type(uint256).max);
    }

    // price p = tokenB(6dec) per 1e18 tokenA. For AVAX=$6.64, PKR 276.42/USD:
    // 1 AVAX -> 6.64*276.42 = 1835.43 PKR = 1835_430000 (6dec) per 1e18 wei.
    function test_TwoOrdersClearUniformPriceWithFee() public {
        uint256 price = 1835_430000; // wad units: tokenB base per 1e18 tokenA
        // Seller offers 1 AVAX at limit <= price; buyer offers enough kPKR at limit >= price.
        _fund(alice, tokenA, 1 ether); // seller of A
        _fund(bob, tokenB, 2000_000000); // buyer of A, has 2000 kPKR

        vm.prank(alice);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, price);
        vm.prank(bob);
        fx.submitOrder(0, BatchFX.Side.BuyA, 1835_430000, price); // spends exactly 1835.43 kPKR to buy 1 A

        vm.warp(block.timestamp + DUR);
        fx.settle(0);

        BatchFX.Settlement memory s = fx.settlementOf(0, 0);
        assertEq(s.clearingPrice, price, "clearing price");

        // Alice claims: receives ~1835.43 kPKR minus 10bps.
        uint256 gross = 1835_430000;
        uint256 fee = gross * 10 / 10_000;
        vm.prank(alice);
        fx.claim(0, 0, 0);
        assertEq(tokenB.balanceOf(alice), gross - fee, "seller net kPKR");

        // Bob claims: receives 1 AVAX minus 10bps, no refund (spent all).
        uint256 aGross = 1 ether;
        uint256 aFee = aGross * 10 / 10_000;
        vm.prank(bob);
        fx.claim(0, 0, 1);
        assertEq(tokenA.balanceOf(bob), aGross - aFee, "buyer net AVAX");
    }

    function test_NonCrossingOrdersRefundFully() public {
        // Seller wants a high price, buyer bids low -> no cross.
        _fund(alice, tokenA, 1 ether);
        _fund(bob, tokenB, 1000_000000);

        vm.prank(alice);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, 2000_000000); // wants >= 2000
        vm.prank(bob);
        fx.submitOrder(0, BatchFX.Side.BuyA, 1000_000000, 1000_000000); // pays <= 1000

        vm.warp(block.timestamp + DUR);
        fx.settle(0);

        vm.prank(alice);
        fx.claim(0, 0, 0);
        vm.prank(bob);
        fx.claim(0, 0, 1);
        assertEq(tokenA.balanceOf(alice), 1 ether, "seller refunded all A");
        assertEq(tokenB.balanceOf(bob), 1000_000000, "buyer refunded all B");
    }

    function test_ProRataWhenSellHeavy() public {
        uint256 price = 1000_000000; // 1000 kPKR per AVAX
        // Two sellers each 1 AVAX (willing 2 A), one buyer demands 1 A.
        _fund(alice, tokenA, 1 ether);
        _fund(carol, tokenA, 1 ether);
        _fund(bob, tokenB, 1000_000000); // buys exactly 1 A at price

        vm.prank(alice);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, price);
        vm.prank(carol);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, price);
        vm.prank(bob);
        fx.submitOrder(0, BatchFX.Side.BuyA, 1000_000000, price);

        vm.warp(block.timestamp + DUR);
        fx.settle(0);

        BatchFX.Settlement memory s = fx.settlementOf(0, 0);
        // matched A = 1, willing sell = 2 -> each seller filled 50%.
        assertEq(s.sellFillWad, WAD / 2, "50% sell fill");

        vm.prank(alice);
        fx.claim(0, 0, 0);
        // Each seller sold 0.5 AVAX -> 500 kPKR gross minus fee, refunded 0.5 AVAX.
        uint256 gross = 500_000000;
        assertEq(tokenB.balanceOf(alice), gross - gross * 10 / 10_000, "alice kPKR");
        assertEq(tokenA.balanceOf(alice), 0.5 ether, "alice AVAX refund");
    }

    function test_HookFiresOnSellerKpkrLeg() public {
        BatchFX fx2 = fx;
        RecordingHook hook = new RecordingHook();
        vm.prank(owner);
        fx2.setHook(IAdvanceHook(address(hook)));
        hook.setTake(100_000000); // take 100 kPKR

        uint256 price = 1000_000000;
        _fund(alice, tokenA, 1 ether); // freelancer selling (receives kPKR)
        _fund(bob, tokenB, 1000_000000);

        vm.prank(alice);
        fx2.submitOrder(0, BatchFX.Side.SellA, 1 ether, price);
        vm.prank(bob);
        fx2.submitOrder(0, BatchFX.Side.BuyA, 1000_000000, price);

        vm.warp(block.timestamp + DUR);
        fx2.settle(0);

        vm.prank(alice);
        fx2.claim(0, 0, 0);

        // Hook saw the SELLER receiving the kPKR (tokenB) leg.
        assertEq(hook.lastUser(), alice, "hook user");
        assertEq(hook.lastToken(), address(tokenB), "hook token is kPKR");
        uint256 gross = 1000_000000;
        uint256 net = gross - gross * 10 / 10_000;
        assertEq(hook.lastAmount(), net, "hook amount = net output");
        // Hook took 100 kPKR; alice got the remainder.
        assertEq(tokenB.balanceOf(address(hook)), 100_000000, "hook pulled");
        assertEq(tokenB.balanceOf(alice), net - 100_000000, "alice remainder");
    }

    function test_RevertingHookDoesNotBrickClaim() public {
        RevertingHook hook = new RevertingHook();
        vm.prank(owner);
        fx.setHook(IAdvanceHook(address(hook)));

        uint256 price = 1000_000000;
        _fund(alice, tokenA, 1 ether);
        _fund(bob, tokenB, 1000_000000);
        vm.prank(alice);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, price);
        vm.prank(bob);
        fx.submitOrder(0, BatchFX.Side.BuyA, 1000_000000, price);
        vm.warp(block.timestamp + DUR);
        fx.settle(0);

        vm.prank(alice);
        fx.claim(0, 0, 0); // must not revert
        uint256 gross = 1000_000000;
        assertEq(tokenB.balanceOf(alice), gross - gross * 10 / 10_000, "alice paid despite hook revert");
    }

    function test_OrderCapReverts() public {
        tokenA.mint(alice, 1000 ether);
        vm.startPrank(alice);
        tokenA.approve(address(fx), type(uint256).max);
        for (uint256 i; i < 48; ++i) {
            fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, 1000_000000);
        }
        vm.expectRevert(BatchFX.OrderBookFull.selector);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, 1000_000000);
        vm.stopPrank();
    }

    /// A full book (48 orders) must still settle inside one block. Half sellers at rising limits, half buyers
    /// at falling limits, so every order is a distinct candidate price (the worst case for `_clear`).
    function test_SettleAtOrderCapFitsInOneBlock() public {
        tokenA.mint(alice, 1000 ether);
        tokenB.mint(bob, 10_000_000_000000);
        vm.prank(alice);
        tokenA.approve(address(fx), type(uint256).max);
        vm.prank(bob);
        tokenB.approve(address(fx), type(uint256).max);
        for (uint256 i; i < 24; ++i) {
            vm.prank(alice);
            fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, 1700_000000 + i * 1_000000);
            vm.prank(bob);
            fx.submitOrder(0, BatchFX.Side.BuyA, 2000_000000, 2000_000000 - i * 1_000000);
        }
        vm.warp(block.timestamp + DUR);
        uint256 g = gasleft();
        fx.settle(0);
        uint256 used = g - gasleft();
        emit log_named_uint("settle gas at the 48-order cap", used);
        assertLt(used, 5_000_000, "settle must fit the C-Chain block gas limit with wide margin");
    }

    function test_SkimCannotTakeEscrowedOrders() public {
        _fund(alice, tokenA, 1 ether);
        vm.prank(alice);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, 1835_430000);
        vm.prank(owner);
        vm.expectRevert(BatchFX.ExceedsAccruedFees.selector);
        fx.skim(address(tokenA), owner, 1);
    }

    function test_SettleBeforeEndReverts() public {
        vm.expectRevert(BatchFX.EpochNotEnded.selector);
        fx.settle(0);
    }

    function test_SubmitAfterEndReverts() public {
        vm.warp(block.timestamp + DUR);
        _fund(alice, tokenA, 1 ether);
        vm.prank(alice);
        vm.expectRevert(BatchFX.EpochEnded.selector);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, 1000_000000);
    }

    function test_FeeAccruesAndSkim() public {
        uint256 price = 1000_000000;
        _fund(alice, tokenA, 1 ether);
        _fund(bob, tokenB, 1000_000000);
        vm.prank(alice);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, price);
        vm.prank(bob);
        fx.submitOrder(0, BatchFX.Side.BuyA, 1000_000000, price);
        vm.warp(block.timestamp + DUR);
        fx.settle(0);
        vm.prank(alice);
        fx.claim(0, 0, 0);
        vm.prank(bob);
        fx.claim(0, 0, 1);

        // Fee retained: 10bps of 1000 kPKR and 10bps of 1 AVAX.
        uint256 kpkrFee = 1000_000000 * 10 / 10_000;
        uint256 avaxFee = uint256(1 ether) * 10 / 10_000;
        assertEq(tokenB.balanceOf(address(fx)), kpkrFee, "kPKR fee held");
        assertEq(tokenA.balanceOf(address(fx)), avaxFee, "AVAX fee held");

        vm.prank(owner);
        fx.skim(address(tokenB), owner, kpkrFee);
        assertEq(tokenB.balanceOf(owner), kpkrFee, "skimmed");
    }
}
