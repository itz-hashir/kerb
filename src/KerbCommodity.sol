// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "solady/tokens/ERC20.sol";
import {OwnableRoles} from "solady/auth/OwnableRoles.sol";

import {KerbRoles} from "./interfaces/IKerb.sol";

/// @title KerbCommodity: a token that stands for a commodity held in custody
/// @notice One token is one unit of the commodity (for example one troy ounce of gold), with 18
///         decimals so small amounts work. New tokens can only be minted up to `reserveCap`, the
///         amount a custodian has attested to hold, the same rule kPKR follows for rupees.
/// @dev `MINTER` is the issuing desk's hot key. `UPDATER` is the attestation signer that publishes
///      `reserveCap`, so a compromised minter cannot raise its own ceiling. Holders can burn
///      their own tokens when they redeem the physical commodity.
contract KerbCommodity is ERC20, OwnableRoles {
    error ReserveCapExceeded(uint256 requestedSupply, uint256 reserveCap);
    error ZeroAddress();

    event ReserveCapUpdated(uint256 oldCap, uint256 newCap);

    string private _name;
    string private _symbol;
    string public unit;

    /// @notice Largest total supply the custodian's attestation currently allows.
    uint256 public reserveCap;

    /// @param name_ Token name, e.g. "Kerb Gold".
    /// @param symbol_ Token symbol, e.g. "kXAU".
    /// @param unit_ What one token stands for, e.g. "1 troy ounce of gold".
    constructor(string memory name_, string memory symbol_, string memory unit_) {
        _name = name_;
        _symbol = symbol_;
        unit = unit_;
        _initializeOwner(msg.sender);
    }

    function name() public view override returns (string memory) {
        return _name;
    }

    function symbol() public view override returns (string memory) {
        return _symbol;
    }

    function decimals() public pure override returns (uint8) {
        return 18;
    }

    /// @notice Set the supply ceiling the custody attestation supports. May be lowered below supply.
    function setReserveCap(uint256 newCap) external onlyOwnerOrRoles(KerbRoles.UPDATER) {
        emit ReserveCapUpdated(reserveCap, newCap);
        reserveCap = newCap;
    }

    /// @notice Mint against attested custody, up to `reserveCap`.
    function mint(address to, uint256 amount) external onlyOwnerOrRoles(KerbRoles.MINTER) {
        if (to == address(0)) revert ZeroAddress();
        uint256 requested = totalSupply() + amount;
        if (requested > reserveCap) revert ReserveCapExceeded(requested, reserveCap);
        _mint(to, amount);
    }

    /// @notice Burn your own tokens (redemption).
    function burn(uint256 amount) external {
        _burn(msg.sender, amount);
    }
}
