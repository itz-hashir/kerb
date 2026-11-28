// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "solady/tokens/ERC20.sol";

/// @dev Fuji stand-in for WAVAX. Matches the canonical wrap/unwrap surface.
contract MockWAVAX is ERC20 {
    event Deposit(address indexed dst, uint256 wad);
    event Withdrawal(address indexed src, uint256 wad);

    function name() public pure override returns (string memory) {
        return "Mock Wrapped AVAX";
    }

    function symbol() public pure override returns (string memory) {
        return "WAVAX";
    }

    function deposit() public payable {
        _mint(msg.sender, msg.value);
        emit Deposit(msg.sender, msg.value);
    }

    function withdraw(uint256 wad) public virtual {
        _burn(msg.sender, wad);
        emit Withdrawal(msg.sender, wad);
        (bool ok,) = msg.sender.call{value: wad}("");
        require(ok, "WAVAX: withdraw failed");
    }

    receive() external payable {
        deposit();
    }
}
