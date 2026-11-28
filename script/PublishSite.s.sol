// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {KerbSite} from "../src/KerbSite.sol";

/// @notice Optional/advanced: publishes frontend/kerb.built.html (addresses injected) into
///         KerbSite as SSTORE2 chunks so the dapp is served by `html()`.
///           KERB_SITE=0x... forge script script/PublishSite.s.sol --rpc-url $FUJI_RPC --broadcast
contract PublishSite is Script {
    uint256 constant CHUNK = 24_000;

    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PK");
        KerbSite site = KerbSite(vm.envAddress("KERB_SITE"));
        bytes memory doc = bytes(vm.readFile("frontend/kerb.built.html"));

        vm.startBroadcast(pk);
        if (site.chunkCount() != 0) site.clearChunks();
        for (uint256 off = 0; off < doc.length; off += CHUNK) {
            uint256 len = doc.length - off < CHUNK ? doc.length - off : CHUNK;
            bytes memory part = new bytes(len);
            for (uint256 i = 0; i < len; ++i) {
                part[i] = doc[off + i];
            }
            site.addChunk(part);
        }
        vm.stopBroadcast();

        console2.log("bytes ", doc.length);
        console2.log("chunks", site.chunkCount());
    }
}
