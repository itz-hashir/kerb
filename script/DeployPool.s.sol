// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console2} from "forge-std/Script.sol";
import {KerbPool} from "../src/KerbPool.sol";
import {IERC20} from "../src/interfaces/IKerb.sol";

/// @notice Adds the open kPKR/USDT liquidity pool next to the live Kerb stack and seeds it.
///         forge script script/DeployPool.s.sol --rpc-url $FUJI_RPC --broadcast
/// @dev Seeds at the oracle rate of 276.42 PKR per USD so the pool opens at the desk price.
contract DeployPool is Script {
    address constant KPKR = 0xda410CC1DE0a2461567133065a8C420BA4710FFe;
    address constant USDT = 0xe84F226eD7CF2cD16cA4992A3Bcb1E4C5b33FcB1;

    uint256 constant SEED_USDT = 100e6; // $100
    uint256 constant SEED_KPKR = 27_642e6; // 100 x 276.42

    function run() external {
        uint256 pk = vm.envUint("DEPLOYER_PK");
        vm.startBroadcast(pk);

        KerbPool pool = new KerbPool(KPKR, USDT);
        IERC20(KPKR).approve(address(pool), SEED_KPKR);
        IERC20(USDT).approve(address(pool), SEED_USDT);
        pool.addLiquidity(SEED_KPKR, SEED_USDT, 0, vm.addr(pk));

        vm.stopBroadcast();
        console2.log("KerbPool", address(pool));
    }
}
