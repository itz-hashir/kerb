// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "solady/auth/Ownable.sol";
import {ERC20} from "solady/tokens/ERC20.sol";

import {kPKR} from "../src/kPKR.sol";
import {PkrOracle} from "../src/PkrOracle.sol";
import {PegModule} from "../src/PegModule.sol";
import {MockUSDT} from "../src/mocks/MockUSDT.sol";
import {IERC20, KerbRoles} from "../src/interfaces/IKerb.sol";

/// @dev Minimal 18-dec token used to test stray-token recovery and the whitelist.
contract StrayToken is ERC20 {
    function name() public pure override returns (string memory) {
        return "Stray";
    }

    function symbol() public pure override returns (string memory) {
        return "STR";
    }

    function decimals() public pure override returns (uint8) {
        return 18;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract PegModuleTest is Test {
    kPKR internal kpkr;
    MockUSDT internal usdt;
    PkrOracle internal oracle;
    PegModule internal peg;

    address internal alice = address(0xA11CE);
    address internal bob = address(0xB0B);
    address internal whale = address(0x5555);
    address internal stranger = address(0x4444);

    /// @dev 280.00000000 PKR per USD, 8 decimals.
    uint256 internal constant PRICE = 280e8;
    /// @dev Inventory funded into the desk in setUp.
    uint256 internal constant KP_INVENTORY = 5_000_000e6;
    uint256 internal constant USDT_INVENTORY = 1_000_000e6;

    event UsdtSold(
        address indexed seller,
        address indexed to,
        uint256 usdtIn,
        uint256 kpkrOut,
        uint256 feeKpkr,
        uint256 price
    );
    event UsdtBought(
        address indexed buyer,
        address indexed to,
        uint256 kpkrIn,
        uint256 usdtOut,
        uint256 feeUsdt,
        uint256 price
    );

    function setUp() public {
        kpkr = new kPKR();
        usdt = new MockUSDT();
        oracle = new PkrOracle();
        peg = new PegModule(kpkr, IERC20(address(usdt)), oracle);

        kpkr.setReserveCap(10_000_000e6);
        oracle.setPrice(PRICE);
        peg.setFees(10, 10);

        // Fund the desk's inventory and the test actor's balances.
        kpkr.mint(address(peg), KP_INVENTORY);
        usdt.mint(address(peg), USDT_INVENTORY);
        usdt.mint(alice, 10_000e6);
        kpkr.mint(alice, 1_000_000e6);
    }

    /* -------------------------------- sells -------------------------------- */

    function test_SellUsdtPaysFromInventory() public {
        vm.prank(alice);
        usdt.approve(address(peg), 1_000e6);

        uint256 aliceUsdtBefore = usdt.balanceOf(alice);
        uint256 bobKpkrBefore = kpkr.balanceOf(bob);
        uint256 supplyBefore = kpkr.totalSupply();

        vm.expectEmit(true, true, true, true, address(peg));
        emit UsdtSold(alice, bob, 1_000e6, 279_720e6, 280e6, PRICE);

        vm.prank(alice);
        uint256 out = peg.sellUsdt(1_000e6, bob);

        // gross = 1000e6 * 280 = 280_000e6; fee = 0.1% = 280e6; out = 279_720e6.
        assertEq(out, 279_720e6);
        assertEq(kpkr.balanceOf(bob) - bobKpkrBefore, 279_720e6);
        assertEq(usdt.balanceOf(alice), aliceUsdtBefore - 1_000e6);

        // kPKR is moved out of inventory, never minted.
        assertEq(kpkr.balanceOf(address(peg)), KP_INVENTORY - 279_720e6);
        assertEq(kpkr.totalSupply(), supplyBefore);
        assertEq(usdt.balanceOf(address(peg)), USDT_INVENTORY + 1_000e6);

        // USDT spread: 1000 - USDT value of 279_720 kPKR = 1 USDT.
        assertEq(peg.feesAccruedUsdt(), 1_000_000);
        assertEq(peg.feesAccruedKpkr(), 0);
    }

    function test_SellUsdtZeroFeeGetsFullRate() public {
        peg.setFees(0, 0);

        vm.startPrank(alice);
        usdt.approve(address(peg), 1_000e6);
        uint256 out = peg.sellUsdt(1_000e6, bob);
        vm.stopPrank();

        assertEq(out, 280_000e6);
        assertEq(kpkr.balanceOf(address(peg)), KP_INVENTORY - 280_000e6);
        assertEq(peg.feesAccruedUsdt(), 0);
    }

    function test_SellUsdtRevertsWhenKpkrInventoryShort() public {
        // A fresh desk with USDT but no kPKR inventory.
        PegModule shortPeg = new PegModule(kpkr, IERC20(address(usdt)), oracle);
        shortPeg.setFees(10, 10);
        usdt.mint(address(shortPeg), 1_000e6);

        vm.startPrank(alice);
        usdt.approve(address(shortPeg), 1_000e6);
        vm.expectRevert(
            abi.encodeWithSelector(PegModule.InsufficientKpkrInventory.selector, 279_720e6, 0)
        );
        shortPeg.sellUsdt(1_000e6, alice);
        vm.stopPrank();
    }

    function test_SellUsdtBoundedByFundedInventory() public {
        usdt.mint(whale, 100_000e6);

        vm.startPrank(whale);
        usdt.approve(address(peg), 20_000e6);
        // 20_000 USDT needs 5_594_400 kPKR out, more than the 5_000_000 funded.
        vm.expectRevert(
            abi.encodeWithSelector(
                PegModule.InsufficientKpkrInventory.selector, 5_594_400e6, 5_000_000e6
            )
        );
        peg.sellUsdt(20_000e6, whale);
        vm.stopPrank();
    }

    /* -------------------------------- buys --------------------------------- */

    function test_BuyUsdtPaysFromInventory() public {
        vm.prank(alice);
        kpkr.approve(address(peg), 280_000e6);

        uint256 aliceKpkrBefore = kpkr.balanceOf(alice);
        uint256 supplyBefore = kpkr.totalSupply();
        uint256 bobUsdtBefore = usdt.balanceOf(bob);

        vm.expectEmit(true, true, true, true, address(peg));
        emit UsdtBought(alice, bob, 280_000e6, 999_000_000, 1_000_000, PRICE);

        vm.prank(alice);
        uint256 out = peg.buyUsdt(280_000e6, bob);

        // gross = 280_000e6 / 280 = 1000 USDT; fee 0.1% = 1 USDT; out = 999 USDT.
        assertEq(out, 999_000_000);
        assertEq(usdt.balanceOf(bob) - bobUsdtBefore, 999_000_000);
        assertEq(kpkr.balanceOf(alice), aliceKpkrBefore - 280_000e6);

        // kPKR is taken into inventory and burned nowhere.
        assertEq(kpkr.balanceOf(address(peg)), KP_INVENTORY + 280_000e6);
        assertEq(kpkr.totalSupply(), supplyBefore);
        assertEq(usdt.balanceOf(address(peg)), USDT_INVENTORY - 999_000_000);

        // The spread on this leg is paid in kPKR, so no USDT fee accrues.
        assertEq(peg.feesAccruedUsdt(), 0);
        assertEq(peg.feesAccruedKpkr(), 280_000_000);
    }

    function test_BuyUsdtZeroFeeGetsFullRate() public {
        peg.setFees(0, 0);

        vm.startPrank(alice);
        kpkr.approve(address(peg), 280_000e6);
        uint256 out = peg.buyUsdt(280_000e6, bob);
        vm.stopPrank();

        assertEq(out, 1_000e6);
        assertEq(kpkr.balanceOf(address(peg)), KP_INVENTORY + 280_000e6);
        assertEq(peg.feesAccruedUsdt(), 0);
        assertEq(peg.feesAccruedKpkr(), 0);
    }

    function test_BuyUsdtRevertsWhenUsdtInventoryShort() public {
        PegModule shortPeg = new PegModule(kpkr, IERC20(address(usdt)), oracle);
        shortPeg.setFees(10, 10);
        usdt.mint(address(shortPeg), 100e6);

        vm.startPrank(alice);
        kpkr.approve(address(shortPeg), 280_000e6);
        vm.expectRevert(
            abi.encodeWithSelector(PegModule.InsufficientUsdtInventory.selector, 999_000_000, 100_000_000)
        );
        shortPeg.buyUsdt(280_000e6, alice);
        vm.stopPrank();
    }

    /* ------------------------------ round trip ----------------------------- */

    function test_RoundTripLosesOnlyFees() public {
        vm.startPrank(alice);
        usdt.approve(address(peg), 1_000e6);
        kpkr.approve(address(peg), type(uint256).max);

        uint256 usdtBefore = usdt.balanceOf(alice);
        uint256 pegUsdtBefore = usdt.balanceOf(address(peg));
        uint256 pegKpkrBefore = kpkr.balanceOf(address(peg));

        uint256 kpkrOut = peg.sellUsdt(1_000e6, alice);
        assertEq(kpkrOut, 279_720e6);

        uint256 usdtOut = peg.buyUsdt(kpkrOut, alice);
        assertEq(usdtOut, 998_001_000);
        vm.stopPrank();

        // Two 10bps legs on a shrinking base: 1000 -> 279_720 kPKR -> 998.001 USDT.
        assertEq(usdtBefore - usdt.balanceOf(alice), 1_999_000);

        // kPKR inventory is exactly restored; the desk gained the USDT spread.
        assertEq(kpkr.balanceOf(address(peg)), pegKpkrBefore);
        assertEq(usdt.balanceOf(address(peg)) - pegUsdtBefore, 1_999_000);

        // 1 USDT came in as the tin spread; 0.999 USDT worth of kPKR as the tout spread.
        assertEq(peg.feesAccruedUsdt(), 1_000_000);
        assertEq(peg.feesAccruedKpkr(), 279_720_000);
    }

    function test_RoundTripZeroFeeIsExact() public {
        peg.setFees(0, 0);

        vm.startPrank(alice);
        usdt.approve(address(peg), 1_000e6);
        kpkr.approve(address(peg), type(uint256).max);

        uint256 usdtBefore = usdt.balanceOf(alice);
        uint256 pegUsdtBefore = usdt.balanceOf(address(peg));
        uint256 pegKpkrBefore = kpkr.balanceOf(address(peg));

        uint256 kpkrOut = peg.sellUsdt(1_000e6, alice);
        assertEq(kpkrOut, 280_000e6);
        uint256 usdtOut = peg.buyUsdt(kpkrOut, alice);
        vm.stopPrank();

        assertEq(usdtOut, 1_000e6);
        assertEq(usdt.balanceOf(alice), usdtBefore);
        assertEq(usdt.balanceOf(address(peg)), pegUsdtBefore);
        assertEq(kpkr.balanceOf(address(peg)), pegKpkrBefore);
        assertEq(peg.feesAccruedUsdt(), 0);
        assertEq(peg.feesAccruedKpkr(), 0);
    }

    /* ------------------------------- pricing ------------------------------- */

    function test_PriceChangeMovesRate() public {
        peg.setFees(0, 0);
        // 285 vs 280 is ~1.79%, inside the oracle's 5% step breaker.
        oracle.setPrice(285e8);

        vm.startPrank(alice);
        usdt.approve(address(peg), 1_000e6);
        uint256 out = peg.sellUsdt(1_000e6, alice);
        vm.stopPrank();

        assertEq(out, 285_000e6);
    }

    function test_StaleOracleBlocksBothDirections() public {
        (uint256 p, uint256 updatedAt) = oracle.latest();
        assertEq(p, PRICE);

        vm.warp(updatedAt + oracle.maxStalePeriod() + 1);

        vm.startPrank(alice);
        usdt.approve(address(peg), 1_000e6);
        vm.expectRevert(
            abi.encodeWithSelector(PkrOracle.StalePrice.selector, updatedAt, oracle.maxStalePeriod())
        );
        peg.sellUsdt(1_000e6, alice);

        kpkr.approve(address(peg), 280_000e6);
        vm.expectRevert(
            abi.encodeWithSelector(PkrOracle.StalePrice.selector, updatedAt, oracle.maxStalePeriod())
        );
        peg.buyUsdt(280_000e6, alice);
        vm.stopPrank();
    }

    /* ---------------------------- never mints ---------------------------- */

    function test_ModuleCannotMintKpkr() public {
        // The desk holds no MINTER role: it moves inventory only.
        assertFalse(kpkr.hasAnyRole(address(peg), KerbRoles.MINTER));

        vm.prank(address(peg));
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        kpkr.mint(alice, 1);
    }

    function test_SwapsDoNotChangeTotalSupply() public {
        uint256 supplyBefore = kpkr.totalSupply();

        vm.startPrank(alice);
        usdt.approve(address(peg), 1_000e6);
        kpkr.approve(address(peg), type(uint256).max);
        uint256 kpkrOut = peg.sellUsdt(1_000e6, alice);
        peg.buyUsdt(kpkrOut / 2, alice);
        vm.stopPrank();

        assertEq(kpkr.totalSupply(), supplyBefore);
    }

    /* -------------------------------- skim -------------------------------- */

    function test_SkimWithdrawsFeesOnlyNotInventory() public {
        vm.startPrank(alice);
        usdt.approve(address(peg), 1_000e6);
        kpkr.approve(address(peg), type(uint256).max);
        uint256 kpkrOut = peg.sellUsdt(1_000e6, alice);
        peg.buyUsdt(kpkrOut, alice);
        vm.stopPrank();

        uint256 ownerUsdtBefore = usdt.balanceOf(address(this));
        peg.skim(address(usdt), address(this));
        assertEq(usdt.balanceOf(address(this)) - ownerUsdtBefore, 1_000_000);
        assertEq(peg.feesAccruedUsdt(), 0);

        // The redemption float is untouched; only the extra spread left with the owner.
        assertEq(usdt.balanceOf(address(peg)), USDT_INVENTORY + 999_000);

        uint256 ownerKpkrBefore = kpkr.balanceOf(address(this));
        peg.skim(address(kpkr), address(this));
        assertEq(kpkr.balanceOf(address(this)) - ownerKpkrBefore, 279_720_000);
        assertEq(peg.feesAccruedKpkr(), 0);
        assertEq(kpkr.balanceOf(address(peg)), KP_INVENTORY - 279_720_000);

        vm.expectRevert(abi.encodeWithSelector(PegModule.NothingToSkim.selector));
        peg.skim(address(usdt), address(this));
    }

    function test_SkimUnauthorized() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        peg.skim(address(usdt), stranger);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        peg.skim(address(usdt), address(0));
    }

    function test_SkimStrayToken() public {
        StrayToken stray = new StrayToken();
        stray.mint(address(peg), 5e18);

        peg.skim(address(stray), bob);

        assertEq(stray.balanceOf(bob), 5e18);
        assertEq(stray.balanceOf(address(peg)), 0);
    }

    function test_SkimZeroAddressReverts() public {
        vm.expectRevert(abi.encodeWithSelector(PegModule.ZeroAddress.selector));
        peg.skim(address(usdt), address(0));
    }

    /* -------------------------------- admin ------------------------------- */

    function test_SetFeesBounded() public {
        peg.setFees(500, 500);
        assertEq(peg.tin(), 500);
        assertEq(peg.tout(), 500);

        vm.expectRevert(abi.encodeWithSelector(PegModule.InvalidFee.selector, 501, 500));
        peg.setFees(501, 500);

        vm.expectRevert(abi.encodeWithSelector(PegModule.InvalidFee.selector, 0, 501));
        peg.setFees(0, 501);
    }

    function test_SetFeesOnlyOwner() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        peg.setFees(1, 1);
    }

    function test_FundPullsInventory() public {
        usdt.mint(address(this), 500e6);
        kpkr.mint(address(this), 100e6);
        usdt.approve(address(peg), 500e6);
        kpkr.approve(address(peg), 100e6);

        peg.fund(address(usdt), 500e6);
        peg.fund(address(kpkr), 100e6);

        assertEq(usdt.balanceOf(address(peg)), USDT_INVENTORY + 500e6);
        assertEq(kpkr.balanceOf(address(peg)), KP_INVENTORY + 100e6);
        (uint256 kpkrBal, uint256 usdtBal) = peg.inventory();
        assertEq(kpkrBal, KP_INVENTORY + 100e6);
        assertEq(usdtBal, USDT_INVENTORY + 500e6);
    }

    function test_FundRejectsUnsupportedTokenAndNonOwner() public {
        StrayToken stray = new StrayToken();
        stray.mint(address(this), 1e18);
        stray.approve(address(peg), 1e18);

        vm.expectRevert(abi.encodeWithSelector(PegModule.UnsupportedToken.selector, address(stray)));
        peg.fund(address(stray), 1e18);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.Unauthorized.selector));
        peg.fund(address(usdt), 1);
    }

    /* ------------------------------ zero input ---------------------------- */

    function test_ZeroInputAndZeroAddressRevert() public {
        vm.startPrank(alice);
        usdt.approve(address(peg), type(uint256).max);
        kpkr.approve(address(peg), type(uint256).max);

        vm.expectRevert(abi.encodeWithSelector(PegModule.ZeroAmount.selector));
        peg.sellUsdt(0, alice);

        vm.expectRevert(abi.encodeWithSelector(PegModule.ZeroAddress.selector));
        peg.sellUsdt(1, address(0));

        vm.expectRevert(abi.encodeWithSelector(PegModule.ZeroAmount.selector));
        peg.buyUsdt(0, alice);

        vm.expectRevert(abi.encodeWithSelector(PegModule.ZeroAddress.selector));
        peg.buyUsdt(1, address(0));
        vm.stopPrank();
    }

    /* --------------------------------- fuzz -------------------------------- */

    function testFuzz_RoundTripCanNeverProfit(uint96 usdtIn) public {
        usdtIn = uint96(bound(usdtIn, 1e6, 10_000e6));

        vm.startPrank(alice);
        usdt.approve(address(peg), usdtIn);
        kpkr.approve(address(peg), type(uint256).max);

        uint256 aliceBefore = usdt.balanceOf(alice);
        uint256 pegBefore = usdt.balanceOf(address(peg));
        uint256 kpkrPegBefore = kpkr.balanceOf(address(peg));
        uint256 supplyBefore = kpkr.totalSupply();

        uint256 kpkrOut = peg.sellUsdt(usdtIn, alice);
        uint256 usdtOut = peg.buyUsdt(kpkrOut, alice);
        vm.stopPrank();

        // Fees are never negative: the arb cannot extract value from the desk.
        assertLe(usdtOut, usdtIn);
        assertEq(aliceBefore - usdt.balanceOf(alice), uint256(usdtIn) - usdtOut);
        assertEq(usdt.balanceOf(address(peg)) - pegBefore, uint256(usdtIn) - usdtOut);

        // Inventory and supply are unchanged in aggregate.
        assertEq(kpkr.balanceOf(address(peg)), kpkrPegBefore);
        assertEq(kpkr.totalSupply(), supplyBefore);

        // The desk can always honour its booked fee claims.
        assertLe(peg.feesAccruedUsdt(), usdt.balanceOf(address(peg)));
    }
}