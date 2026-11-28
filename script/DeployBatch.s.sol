// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {BatchFX} from "../src/BatchFX.sol";
import {KerbRouter} from "../src/KerbRouter.sol";
import {AdvancePool} from "../src/AdvancePool.sol";
import {IWAVAX, IAdvanceHook} from "../src/interfaces/IKerb.sol";

/// @notice Redeploys the hourly auction (BatchFX) and its AVAX router with the fixed `skim`
///         (owner can only withdraw booked fees, never escrowed orders) and the 48-order cap, then
///         rewires the advance pool hook and recreates the three markets.
///         forge script script/DeployBatch.s.sol --rpc-url $FUJI_RPC --broadcast
contract DeployBatch is Script {
    address constant WAVAX = 0xd00ae08403B9bbb9124bB305C09058E32C39A48c;
    address constant KPKR = 0xda410CC1DE0a2461567133065a8C420BA4710FFe;
    address constant USDT = 0xe84F226eD7CF2cD16cA4992A3Bcb1E4C5b33FcB1;
    address constant XOGDC = 0xc6bca4F6d996F6EAC5eeB12062251A099DCf1ecE;
    address constant ADVANCE_POOL = 0xbaD00e63A585fafd25456583A095d9cd67bd8da5;
    uint64 constant EPOCH = 1 hours;

    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PK");
        vm.startBroadcast(pk);

        BatchFX fx = new BatchFX(vm.addr(pk));
        KerbRouter router = new KerbRouter(IWAVAX(WAVAX), fx);

        AdvancePool(ADVANCE_POOL).setHookCaller(address(fx));
        fx.setHook(IAdvanceHook(ADVANCE_POOL));

        fx.createMarket(USDT, KPKR, EPOCH); // 0
        fx.createMarket(WAVAX, KPKR, EPOCH); // 1
        fx.createMarket(XOGDC, KPKR, EPOCH); // 2

        vm.stopBroadcast();
        console2.log("BatchFX", address(fx));
        console2.log("KerbRouter", address(router));
    }
}
