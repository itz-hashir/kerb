// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "solady/auth/Ownable.sol";
import {ERC20} from "solady/tokens/ERC20.sol";

import {kPKR} from "../src/kPKR.sol";
import {KerbRoles} from "../src/interfaces/IKerb.sol";

contract kPKRTest is Test {
    kPKR internal token;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal minter = address(0x1111);
    address internal pauser = address(0x2222);
    address internal attester = address(0x3333);
    address internal stranger = address(0x4444);

    uint256 internal constant CAP = 1_000_000e6;

    event ReserveCapUpdated(uint256 oldCap, uint256 newCap);
    event PausedSet(bool paused);

    function setUp() public {
        token = new kPKR();
        token.grantRoles(minter, KerbRoles.MINTER);
        token.grantRoles(pauser, KerbRoles.PAUSER);
        token.grantRoles(attester, KerbRoles.UPDATER);
        token.setReserveCap(CAP);
    }

    /* ------------------------------- metadata ------------------------------- */

    function test_Metadata() public view {
        assertEq(token.name(), "Kerb Rupee");
        assertEq(token.symbol(), "kPKR");
        assertEq(token.decimals(), 6);
        assertEq(token.owner(), address(this));
        assertEq(token.reserveCap(), CAP);
    }

    /* -------------------------- mint / reserve cap -------------------------- */

    function test_MintWithinCap() public {
        vm.prank(minter);
        token.mint(alice, 400e6);

        assertEq(token.totalSupply(), 400e6);
        assertEq(token.balanceOf(alice), 400e6);
    }

    function test_MintRevertsPastCap() public {
        vm.prank(minter);
        token.mint(alice, CAP);

        assertEq(token.totalSupply(), CAP);

        vm.prank(minter);
        vm.expectRevert(abi.encodeWithSelector(kPKR.ReserveCapExceeded.selector, CAP + 1, CAP));
        token.mint(alice, 1);
    }

    function test_MintWithoutCapReverts() public {
        kPKR fresh = new kPKR();
        assertEq(fresh.reserveCap(), 0);

        vm.expectRevert(abi.encodeWithSelector(kPKR.ReserveCapExceeded.selector, 1, 0));
        fresh.mint(alice, 1);
    }

    function test_MintRevertsWithoutMinterRole() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        token.mint(alice, 1);

        // The owner bypasses the role bit.
        token.mint(alice, 1);
        assertEq(token.balanceOf(alice), 1);
    }

    function test_MintToZeroAddressReverts() public {
        vm.expectRevert(abi.encodeWithSelector(kPKR.ZeroAddress.selector));
        token.mint(address(0), 1);
    }

    function test_SetReserveCapByAttester() public {
        vm.expectEmit(true, true, true, true, address(token));
        emit ReserveCapUpdated(CAP, 2_000_000e6);

        vm.prank(attester);
        token.setReserveCap(2_000_000e6);

        assertEq(token.reserveCap(), 2_000_000e6);
    }

    function test_SetReserveCapUnauthorized() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        token.setReserveCap(1);
    }

    function test_CapBelowSupplyBlocksMintUntilBurned() public {
        vm.prank(minter);
        token.mint(alice, 400e6);

        token.setReserveCap(100e6);

        vm.prank(minter);
        vm.expectRevert(abi.encodeWithSelector(kPKR.ReserveCapExceeded.selector, 400e6 + 1, 100e6));
        token.mint(alice, 1);

        // Burn down to 99 and the remaining 1 unit of headroom becomes usable.
        vm.prank(minter);
        token.burn(alice, 301e6);
        assertEq(token.totalSupply(), 99e6);

        vm.prank(minter);
        token.mint(alice, 1e6);
        assertEq(token.totalSupply(), 100e6);

        vm.prank(minter);
        vm.expectRevert(abi.encodeWithSelector(kPKR.ReserveCapExceeded.selector, 100e6 + 1, 100e6));
        token.mint(alice, 1);
    }

    /* ------------------------------- burning ------------------------------- */

    function test_BurnReducesSupply() public {
        vm.prank(minter);
        token.mint(alice, 100e6);

        vm.prank(minter);
        token.burn(alice, 40e6);

        assertEq(token.totalSupply(), 60e6);
        assertEq(token.balanceOf(alice), 60e6);
    }

    function test_BurnOverBalanceReverts() public {
        vm.prank(minter);
        token.mint(alice, 10e6);

        vm.prank(minter);
        vm.expectRevert(abi.encodeWithSelector(ERC20.InsufficientBalance.selector));
        token.burn(alice, 11e6);
    }

    function test_BurnUnauthorized() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        token.burn(alice, 1);
    }

    /* ------------------------------- pausing ------------------------------- */

    function test_PauseBlocksTransfersButNotMintOrBurn() public {
        vm.prank(minter);
        token.mint(alice, 100e6);

        vm.prank(alice);
        token.approve(bob, 50e6);

        vm.expectEmit(true, true, true, true, address(token));
        emit PausedSet(true);
        vm.prank(pauser);
        token.setPaused(true);
        assertTrue(token.paused());

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(kPKR.TransfersPaused.selector));
        token.transfer(bob, 1);

        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(kPKR.TransfersPaused.selector));
        token.transferFrom(alice, bob, 1);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(kPKR.TransfersPaused.selector));
        token.transfer(alice, 1);

        // Issuance and redemption still work during a pause.
        vm.prank(minter);
        token.mint(bob, 10e6);
        assertEq(token.balanceOf(bob), 10e6);

        vm.prank(minter);
        token.burn(bob, 5e6);
        assertEq(token.balanceOf(bob), 5e6);
        assertEq(token.totalSupply(), 105e6);

        vm.prank(pauser);
        token.setPaused(false);

        vm.prank(alice);
        token.transfer(bob, 7e6);
        assertEq(token.balanceOf(bob), 12e6);
    }

    function test_SetPausedUnauthorized() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        token.setPaused(true);

        // Owner can pause.
        token.setPaused(true);
        assertTrue(token.paused());
    }

    /* --------------------------------- fuzz --------------------------------- */

    function testFuzz_MintRespectsCap(uint96 amount) public {
        amount = uint96(bound(amount, 1, CAP));

        vm.startPrank(minter);
        token.mint(alice, amount);
        assertEq(token.totalSupply(), amount);

        // Fill the remaining headroom exactly, then one more unit must not fit.
        token.mint(alice, CAP - amount);
        assertEq(token.totalSupply(), CAP);
        vm.stopPrank();

        vm.prank(minter);
        vm.expectRevert(abi.encodeWithSelector(kPKR.ReserveCapExceeded.selector, CAP + 1, CAP));
        token.mint(alice, 1);
    }
}