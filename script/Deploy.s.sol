// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {kPKR} from "../src/kPKR.sol";
import {PkrOracle} from "../src/PkrOracle.sol";
import {PegModule} from "../src/PegModule.sol";
import {BatchFX} from "../src/BatchFX.sol";
import {KerbRouter} from "../src/KerbRouter.sol";
import {AdvancePool} from "../src/AdvancePool.sol";
import {PsxTracker} from "../src/PsxTracker.sol";
import {KerbSite} from "../src/KerbSite.sol";
import {MockUSDT} from "../src/mocks/MockUSDT.sol";
import {KerbRoles, IERC20, IPkrOracle, IWAVAX, IAdvanceHook} from "../src/interfaces/IKerb.sol";

/// @notice Deploys and wires the full Kerb stack on Avalanche Fuji, then chunks the
///         on-chain dapp into KerbSite. Run with:
///           forge script script/Deploy.s.sol --rpc-url $FUJI_RPC --broadcast
/// @dev Fuji WAVAX is live at 0xd00ae08403B9bbb9124bB305C09058E32C39A48c. USDT is mocked.
contract Deploy is Script {
    // Live Fuji WAVAX.
    address constant FUJI_WAVAX = 0xd00ae08403B9bbb9124bB305C09058E32C39A48c;

    // Seed parameters.
    uint256 constant USD_PKR = 276_42000000; // 276.42, 8 dec
    uint256 constant RESERVE_CAP = 1_000_000_000000; // 1,000,000 kPKR (6 dec)
    uint256 constant PSM_KPKR_INVENTORY = 200_000_000000; // 200k kPKR
    uint256 constant PSM_USDT_INVENTORY = 50_000_000000; // 50k USDT (6 dec)
    uint64 constant EPOCH = 1 hours;

    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PK");
        address me = vm.addr(pk);
        vm.startBroadcast(pk);

        // --- Core tokens / oracle ---
        MockUSDT usdt = new MockUSDT();
        kPKR kpkr = new kPKR();
        PkrOracle oracle = new PkrOracle();
        oracle.setPrice(USD_PKR);

        // --- Peg desk (inventory-only) ---
        PegModule peg = new PegModule(IERC20(address(kpkr)), IERC20(address(usdt)), IPkrOracle(address(oracle)));

        // --- Trading ---
        BatchFX fx = new BatchFX(me);
        KerbRouter router = new KerbRouter(IWAVAX(FUJI_WAVAX), fx);

        // --- Advances (kPKR vault) + hook wiring ---
        AdvancePool pool = new AdvancePool(address(kpkr));
        pool.setHookCaller(address(fx));
        fx.setHook(IAdvanceHook(address(pool)));

        // --- PSX tracker (one sample equity) ---
        PsxTracker psx = new PsxTracker("xOGDC");
        psx.grantRoles(me, KerbRoles.AP);
        psx.setAttestedReserve(1_000_000 ether);

        // --- On-chain site ---
        KerbSite site = new KerbSite();

        // --- Mint reserve-capped kPKR to seed PSM inventory + advance pool ---
        kpkr.setReserveCap(RESERVE_CAP);
        kpkr.mint(me, PSM_KPKR_INVENTORY + 100_000_000000);
        usdt.mint(me, PSM_USDT_INVENTORY + 100_000_000000);

        // Fund the peg desk inventory.
        kpkr.approve(address(peg), type(uint256).max);
        usdt.approve(address(peg), type(uint256).max);
        peg.fund(address(kpkr), PSM_KPKR_INVENTORY);
        peg.fund(address(usdt), PSM_USDT_INVENTORY);

        // Seed the advance vault with LP liquidity and give the deployer a demo credit line.
        kpkr.approve(address(pool), type(uint256).max);
        pool.deposit(80_000_000000, me);
        pool.setCreditLine(me, 20_000_000000);

        // --- Markets: USDT/kPKR, WAVAX/kPKR, PSX/kPKR ---
        fx.createMarket(address(usdt), address(kpkr), EPOCH); // 0
        fx.createMarket(FUJI_WAVAX, address(kpkr), EPOCH); // 1
        fx.createMarket(address(psx), address(kpkr), EPOCH); // 2

        vm.stopBroadcast();

        console2.log("MockUSDT   ", address(usdt));
        console2.log("kPKR       ", address(kpkr));
        console2.log("PkrOracle  ", address(oracle));
        console2.log("PegModule  ", address(peg));
        console2.log("BatchFX    ", address(fx));
        console2.log("KerbRouter ", address(router));
        console2.log("AdvancePool", address(pool));
        console2.log("PsxTracker ", address(psx));
        console2.log("KerbSite   ", address(site));
    }
}
