// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {BatchFX} from "../src/BatchFX.sol";
import {KerbRouter} from "../src/KerbRouter.sol";
import {MockWAVAX} from "../src/mocks/MockWAVAX.sol";
import {IWAVAX} from "../src/interfaces/IKerb.sol";
import {ERC20} from "solady/tokens/ERC20.sol";

contract KpkrMock is ERC20 {
    function name() public pure override returns (string memory) {
        return "Kerb Rupee";
    }

    function symbol() public pure override returns (string memory) {
        return "kPKR";
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amt) external {
        _mint(to, amt);
    }
}

contract KerbRouterTest is Test {
    BatchFX fx;
    KerbRouter router;
    MockWAVAX wavax;
    KpkrMock kpkr;

    address owner = address(0xAB);
    address user = address(0xF1); // freelancer swapping AVAX -> kPKR
    address bob = address(0xB2); // counterparty buying AVAX with kPKR

    uint64 constant DUR = 1 hours;

    function setUp() public {
        vm.prank(owner);
        fx = new BatchFX(owner);
        wavax = new MockWAVAX();
        kpkr = new KpkrMock();
        router = new KerbRouter(IWAVAX(address(wavax)), fx);

        // Market: tokenA = WAVAX, tokenB = kPKR.
        vm.prank(owner);
        fx.createMarket(address(wavax), address(kpkr), DUR);

        vm.deal(user, 10 ether);
    }

    function test_SwapAvaxInThenClaimForReturnsKpkrAndUnwinds() public {
        uint256 price = 1000_000000; // 1000 kPKR per AVAX

        // User sells 1 AVAX natively through the router.
        vm.prank(user);
        router.swapAvaxIn{value: 1 ether}(0, price);

        // Counterparty buys 1 AVAX with 1000 kPKR directly on BatchFX.
        kpkr.mint(bob, 1000_000000);
        vm.startPrank(bob);
        kpkr.approve(address(fx), type(uint256).max);
        fx.submitOrder(0, BatchFX.Side.BuyA, 1000_000000, price);
        vm.stopPrank();

        vm.warp(block.timestamp + DUR);
        fx.settle(0);

        // Anyone settles the router ticket; proceeds go to the user as kPKR.
        router.claimFor(0);

        uint256 gross = 1000_000000;
        uint256 net = gross - gross * 10 / 10_000;
        assertEq(kpkr.balanceOf(user), net, "user received net kPKR");
        // Router holds nothing afterwards.
        assertEq(kpkr.balanceOf(address(router)), 0, "router drained kPKR");
        assertEq(wavax.balanceOf(address(router)), 0, "router drained WAVAX");
    }

    function test_UnfilledAvaxRefundedAsNativeAvax() public {
        // No counterparty: the AVAX order goes unfilled and must come back as native AVAX.
        vm.prank(user);
        router.swapAvaxIn{value: 2 ether}(0, 1000_000000);

        vm.warp(block.timestamp + DUR);
        fx.settle(0);

        uint256 balBefore = user.balance;
        router.claimFor(0);
        assertEq(user.balance - balBefore, 2 ether, "full AVAX refund unwrapped");
        assertEq(wavax.balanceOf(address(router)), 0, "no WAVAX stuck");
    }

    function test_DoubleClaimReverts() public {
        vm.prank(user);
        router.swapAvaxIn{value: 1 ether}(0, 1000_000000);
        vm.warp(block.timestamp + DUR);
        fx.settle(0);
        router.claimFor(0);
        vm.expectRevert(KerbRouter.AlreadyClaimed.selector);
        router.claimFor(0);
    }

    function test_ZeroValueReverts() public {
        vm.prank(user);
        vm.expectRevert(KerbRouter.ZeroValue.selector);
        router.swapAvaxIn{value: 0}(0, 1000_000000);
    }

    function test_SwapAvaxOutThenClaimForReturnsNativeAvax() public {
        uint256 price = 1000_000000; // 1000 kPKR per AVAX

        // User buys AVAX with 1000 kPKR through the router.
        kpkr.mint(user, 1000_000000);
        vm.startPrank(user);
        kpkr.approve(address(router), type(uint256).max);
        uint256 ticketId = router.swapAvaxOut(0, 1000_000000, price);
        vm.stopPrank();
        assertEq(ticketId, 0, "first ticket");
        assertTrue(router.ticket(ticketId).buy, "ticket recorded as BuyA");
        assertEq(kpkr.balanceOf(user), 0, "router pulled kPKR");

        // Counterparty sells 1 AVAX (as WAVAX) directly on BatchFX.
        vm.deal(bob, 1 ether);
        vm.startPrank(bob);
        wavax.deposit{value: 1 ether}();
        wavax.approve(address(fx), type(uint256).max);
        fx.submitOrder(0, BatchFX.Side.SellA, 1 ether, price);
        vm.stopPrank();

        vm.warp(block.timestamp + DUR);
        fx.settle(0);

        uint256 balBefore = user.balance;
        router.claimFor(ticketId);

        uint256 gross = 1 ether;
        uint256 net = gross - gross * 10 / 10_000;
        assertEq(user.balance - balBefore, net, "user received net native AVAX");
        assertEq(kpkr.balanceOf(user), 0, "no kPKR refunded on a full fill");
        assertEq(wavax.balanceOf(address(router)), 0, "router drained WAVAX");
        assertEq(kpkr.balanceOf(address(router)), 0, "router drained kPKR");
    }

    function test_UnfilledSwapAvaxOutRefundsKpkr() public {
        kpkr.mint(user, 500_000000);
        vm.startPrank(user);
        kpkr.approve(address(router), type(uint256).max);
        router.swapAvaxOut(0, 500_000000, 1000_000000);
        vm.stopPrank();

        vm.warp(block.timestamp + DUR);
        fx.settle(0);

        uint256 balBefore = user.balance;
        router.claimFor(0);
        assertEq(kpkr.balanceOf(user), 500_000000, "full kPKR refund");
        assertEq(user.balance, balBefore, "no AVAX on an unfilled buy");
        assertEq(kpkr.balanceOf(address(router)), 0, "no kPKR stuck");
    }

    function test_ZeroSwapAvaxOutReverts() public {
        vm.prank(user);
        vm.expectRevert(KerbRouter.ZeroValue.selector);
        router.swapAvaxOut(0, 0, 1000_000000);
    }
}
