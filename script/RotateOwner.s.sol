// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {KerbRoles} from "../src/interfaces/IKerb.sol";

interface IOwnableRoles {
    function owner() external view returns (address);
    function transferOwnership(address) external payable;
    function grantRoles(address, uint256) external payable;
    function rolesOf(address) external view returns (uint256);
    function revokeRoles(address, uint256) external payable;
}

/// @notice Moves every Kerb admin right off the exposed deployer key onto NEW_OWNER.
///         NEW_OWNER=0x... CONFIRM_OWNER=0x... forge script script/RotateOwner.s.sol --rpc-url $FUJI_RPC --broadcast
/// @dev    Solady's transferOwnership is one-step, so a typo is permanent. The script therefore refuses to run unless
///         CONFIRM_OWNER repeats NEW_OWNER exactly, and unless NEW_OWNER is neither zero nor the old key.
///         The share-price feed keeps its separate push-only UPDATER and is not touched.
contract RotateOwner is Script {
    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PK");
        address old = vm.addr(pk);
        address next = vm.envAddress("NEW_OWNER");
        require(next == vm.envAddress("CONFIRM_OWNER"), "NEW_OWNER and CONFIRM_OWNER differ");
        require(next != address(0) && next != old, "bad NEW_OWNER");

        address[8] memory owned = [
            0xda410CC1DE0a2461567133065a8C420BA4710FFe, // kPKR
            0xcbf3e98458a1e8263c945B1aACE3a37E67d925Ee, // PkrOracle
            0xdc16294e8Ea02a8DCbf28775c17465B6dE8e7AF5, // PegModule
            0x0c576D8f590e3F61f4C7B05d490ea497Ca665Df9, // BatchFX
            0xbaD00e63A585fafd25456583A095d9cd67bd8da5, // AdvancePool
            0xc6bca4F6d996F6EAC5eeB12062251A099DCf1ecE, // PsxTracker
            0x4e4c544DAC174C505524cE90Ae00f8b099590048, // KerbSite
            vm.envAddress("PSX_FEED") // OGDC price feed
        ];
        address psx = owned[5];

        vm.startBroadcast(pk);
        // hand the stock-desk role over before the old key loses it
        IOwnableRoles(psx).grantRoles(next, KerbRoles.AP);
        IOwnableRoles(psx).revokeRoles(old, KerbRoles.AP);
        for (uint256 i = 0; i < owned.length; ++i) {
            IOwnableRoles(owned[i]).transferOwnership(next);
        }
        vm.stopBroadcast();

        for (uint256 i = 0; i < owned.length; ++i) {
            require(IOwnableRoles(owned[i]).owner() == next, "owner not moved");
            console2.log(owned[i], "now owned by", next);
        }
        require(IOwnableRoles(psx).rolesOf(next) & KerbRoles.AP != 0, "AP not granted");
    }
}
