// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "solady/tokens/ERC20.sol";

/// @dev Fuji stand-in for USDT (6 decimals). Open faucet mint for testnet.
contract MockUSDT is ERC20 {
    function name() public pure override returns (string memory) {
        return "Mock Tether USD";
    }

    function symbol() public pure override returns (string memory) {
        return "USDT";
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
