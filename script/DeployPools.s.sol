// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {KerbPair} from "../src/KerbPair.sol";
import {KerbCommodity} from "../src/KerbCommodity.sol";
import {KerbAvaxRouter} from "../src/KerbAvaxRouter.sol";
import {PsxTracker} from "../src/PsxTracker.sol";
import {kPKR} from "../src/kPKR.sol";
import {IERC20, KerbRoles} from "../src/interfaces/IKerb.sol";

/// @notice Adds the AVAX/PKR pool, three commodity pools (gold, silver, platinum) and three
///         tokenized-stock pools (OGDC, HUBC, LUCK) next to the live Kerb stack, and seeds each
///         one at the market price of the day (PKR per unit = USD price x 276.42).
///         forge script script/DeployPools.s.sol --rpc-url $FUJI_RPC --broadcast
/// @dev Testnet seeding: the deployer owns kPKR, the commodity tokens and the stock trackers, so
///      it mints the seed inventory itself. kPKR stays under its attested `reserveCap`.
contract DeployPools is Script {
    address constant KPKR = 0xda410CC1DE0a2461567133065a8C420BA4710FFe;
    address constant WAVAX = 0xd00ae08403B9bbb9124bB305C09058E32C39A48c;
    address constant XOGDC = 0xc6bca4F6d996F6EAC5eeB12062251A099DCf1ecE;

    // Seed sizes: units of the asset (18 dp) against kPKR (6 dp). Prices checked 2026-11-28:
    // AVAX $6.51, gold $3,650/oz, silver $43.23/oz, platinum $1,316.20/oz, OGDC Rs310.02,
    // HUBC Rs212.01, LUCK Rs423.61.
    uint256 constant AVAX_U = 0.2e18;
    uint256 constant AVAX_K = 359_898_000;
    uint256 constant XAU_U = 0.05e18;
    uint256 constant XAU_K = 50_446_650_000;
    uint256 constant XAG_U = 4.2e18;
    uint256 constant XAG_K = 50_188_470_000;
    uint256 constant XPT_U = 0.14e18;
    uint256 constant XPT_K = 50_935_360_000;
    uint256 constant OGDC_U = 160e18;
    uint256 constant OGDC_K = 49_603_200_000;
    uint256 constant HUBC_U = 235e18;
    uint256 constant HUBC_K = 49_822_350_000;
    uint256 constant LUCK_U = 118e18;
    uint256 constant LUCK_K = 49_985_980_000;

    uint256 constant CUSTODY_CAP = 1_000_000e18; // attested units for the new tokens

    address internal me; // the broadcaster; msg.sender inside helpers would be the script contract

    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PK");
        me = vm.addr(pk);
        vm.startBroadcast(pk);

        // kPKR for all seeds, minted by the owner within the attested cap
        uint256 kNeed = AVAX_K + XAU_K + XAG_K + XPT_K + OGDC_K + HUBC_K + LUCK_K;
        kPKR(KPKR).mint(me, kNeed);

        // AVAX pool: WAVAX/kPKR plus the router that lets people use plain AVAX
        KerbPair avaxPair = new KerbPair(WAVAX, KPKR, "AVAX");
        KerbAvaxRouter router = new KerbAvaxRouter(avaxPair);
        IERC20(KPKR).approve(address(router), AVAX_K);
        router.addLiquidityAvax{value: AVAX_U}(AVAX_K, 0, me);

        // commodity pools
        address gold = _commodity("Kerb Gold", "kXAU", "1 troy ounce of gold", XAU_U);
        address silver = _commodity("Kerb Silver", "kXAG", "1 troy ounce of silver", XAG_U);
        address platinum = _commodity("Kerb Platinum", "kXPT", "1 troy ounce of platinum", XPT_U);
        address pGold = _pool(gold, "Gold", XAU_U, XAU_K);
        address pSilver = _pool(silver, "Silver", XAG_U, XAG_K);
        address pPlat = _pool(platinum, "Platinum", XPT_U, XPT_K);

        // tokenized stocks: xOGDC already exists, HUBC and LUCK are new trackers
        PsxTracker xhubc = new PsxTracker("xHUBC");
        PsxTracker xluck = new PsxTracker("xLUCK");
        for (uint256 i; i < 2; ++i) {
            PsxTracker t = i == 0 ? xhubc : xluck;
            t.grantRoles(me, KerbRoles.AP);
            t.setAttestedReserve(CUSTODY_CAP);
        }
        PsxTracker(XOGDC).mint(me, OGDC_U);
        xhubc.mint(me, HUBC_U);
        xluck.mint(me, LUCK_U);
        address pOgdc = _pool(XOGDC, "OGDC", OGDC_U, OGDC_K);
        address pHubc = _pool(address(xhubc), "HUBC", HUBC_U, HUBC_K);
        address pLuck = _pool(address(xluck), "LUCK", LUCK_U, LUCK_K);

        vm.stopBroadcast();

        console2.log("avaxPair", address(avaxPair));
        console2.log("avaxRouter", address(router));
        console2.log("kXAU", gold);
        console2.log("kXAG", silver);
        console2.log("kXPT", platinum);
        console2.log("poolGold", pGold);
        console2.log("poolSilver", pSilver);
        console2.log("poolPlatinum", pPlat);
        console2.log("xHUBC", address(xhubc));
        console2.log("xLUCK", address(xluck));
        console2.log("poolOGDC", pOgdc);
        console2.log("poolHUBC", pHubc);
        console2.log("poolLUCK", pLuck);
    }

    function _commodity(string memory name, string memory sym, string memory unit, uint256 mintUnits)
        internal
        returns (address)
    {
        KerbCommodity c = new KerbCommodity(name, sym, unit);
        c.setReserveCap(CUSTODY_CAP);
        c.mint(me, mintUnits);
        return address(c);
    }

    function _pool(address token, string memory label, uint256 units, uint256 kUnits) internal returns (address) {
        KerbPair p = new KerbPair(token, KPKR, label);
        IERC20(token).approve(address(p), units);
        IERC20(KPKR).approve(address(p), kUnits);
        p.addLiquidity(units, kUnits, 0, me);
        return address(p);
    }
}
