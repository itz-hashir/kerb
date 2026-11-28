// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {PkrOracle} from "../src/PkrOracle.sol";
import {KerbRoles} from "../src/interfaces/IKerb.sol";

/// @notice Deploys a second PkrOracle instance used as the OGDC share-price feed (PKR per share, 8 decimals)
///         and hands the UPDATER role to a separate low-privilege key. The updater can only push prices.
///           UPDATER_ADDR=0x... forge script script/DeployPsxFeed.s.sol --rpc-url $FUJI_RPC --broadcast
/// @dev    Share prices move more than FX and trade five days a week, so the breaker is 10% per push (PSX's own
///         daily limit is 7.5%) and the stale window is 4 days, which covers a weekend plus a public holiday.
contract DeployPsxFeed is Script {
    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PK");
        address updater = vm.envAddress("UPDATER_ADDR");
        vm.startBroadcast(pk);
        PkrOracle feed = new PkrOracle();
        feed.setMaxDeviationBps(1_000);
        feed.setMaxStalePeriod(4 days);
        feed.grantRoles(updater, KerbRoles.UPDATER);
        vm.stopBroadcast();
        console2.log("PsxFeed", address(feed));
    }
}
