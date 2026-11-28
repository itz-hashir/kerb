// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "solady/tokens/ERC20.sol";
import {OwnableRoles} from "solady/auth/OwnableRoles.sol";

import {IERC20, IKerbMintable, KerbRoles} from "./interfaces/IKerb.sol";

/// @title kPKR — PKR-denominated settlement token
/// @notice ERC20 with 6 decimals (mirrors USDT precision so a USD/PKR oracle with
///        8 decimals converts 1:1 in unit space). Supply may only grow up to the
///        reserve attestation cap, and peer-to-peer transfers can be paused in an
///        incident while redemption (burn) and attestation-driven issuance (mint)
///        keep working.
/// @dev Roles (solady `OwnableRoles`):
///      - `MINTER` — hot key that mints/burns against attested reserves (reserve
///        redemption desk). PegModule deliberately does NOT hold it: it swaps only
///        from its own inventory and must never create kPKR.
///      - `PAUSER` — incident responder that can freeze peer transfers.
///      - `UPDATER` — the reserve attestation signer that publishes `reserveCap`.
///      The owner is the protocol multisig and can do everything the roles can.
contract kPKR is ERC20, OwnableRoles, IKerbMintable {
    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                       CUSTOM ERRORS                        */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev Minting `amount` would push total supply past the attested reserve cap.
    error ReserveCapExceeded(uint256 requestedSupply, uint256 reserveCap);
    /// @dev Peer-to-peer transfers are administratively paused.
    error TransfersPaused();
    /// @dev Mint recipient is the zero address.
    error ZeroAddress();

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                           EVENTS                           */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev Emitted when the reserve attestation cap changes.
    event ReserveCapUpdated(uint256 oldCap, uint256 newCap);
    /// @dev Emitted when the transfer pause flag changes.
    event PausedSet(bool paused);

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          STORAGE                           */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @notice Maximum total supply allowed by the latest reserve attestation (6 dec).
    /// @dev Starts at zero: no kPKR can exist until the attestation signer publishes
    ///      the first cap. This is the "secure mint" gate — issuance is bounded by
    ///      attested HQLA, never by a hot key's discretion alone.
    uint256 public reserveCap;

    /// @notice When true, transfers between accounts are blocked.
    bool public paused;

    constructor() {
        _initializeOwner(msg.sender);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                      ERC20 METADATA                        */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @inheritdoc ERC20
    function name() public pure override returns (string memory) {
        return "Kerb Rupee";
    }

    /// @inheritdoc ERC20
    function symbol() public pure override returns (string memory) {
        return "kPKR";
    }

    /// @inheritdoc ERC20
    function decimals() public pure override(ERC20, IERC20) returns (uint8) {
        return 6;
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                   IKerbMintable ERC20 BRIDGE               */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    // solady's ERC20 and IKerbMintable both declare the ERC20 surface, so the
    // compiler needs an explicit override merging the two bases. Each forwards to
    // solady's assembly implementation.

    /// @inheritdoc ERC20
    function totalSupply() public view override(ERC20, IERC20) returns (uint256) {
        return super.totalSupply();
    }

    /// @inheritdoc ERC20
    function balanceOf(address owner) public view override(ERC20, IERC20) returns (uint256) {
        return super.balanceOf(owner);
    }

    /// @inheritdoc ERC20
    function transfer(address to, uint256 amount) public override(ERC20, IERC20) returns (bool) {
        return super.transfer(to, amount);
    }

    /// @inheritdoc ERC20
    function transferFrom(address from, address to, uint256 amount)
        public
        override(ERC20, IERC20)
        returns (bool)
    {
        return super.transferFrom(from, to, amount);
    }

    /// @inheritdoc ERC20
    function approve(address spender, uint256 amount) public override(ERC20, IERC20) returns (bool) {
        return super.approve(spender, amount);
    }

    /// @inheritdoc ERC20
    function allowance(address owner, address spender)
        public
        view
        override(ERC20, IERC20)
        returns (uint256)
    {
        return super.allowance(owner, spender);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                     ISSUANCE & BURNING                     */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @notice Set the maximum total supply permitted by the reserve attestation.
    /// @dev Callable by the owner or by the RESERVE attestation signer. We deliberately
    ///      map that signer onto the `UPDATER` attestation role rather than `MINTER`:
    ///      `MINTER` is the hot issuance key held by the reserve desk, and a compromised
    ///      hot key must not be able to raise its own ceiling. `UPDATER` is the same role
    ///      that publishes oracle prices, i.e. the off-chain attestation service.
    ///      Lowering the cap below current supply is allowed: it freezes new issuance
    ///      until redemptions bring supply back under the attested value.
    /// @param newCap New cap in kPKR units (6 decimals).
    function setReserveCap(uint256 newCap) external onlyOwnerOrRoles(KerbRoles.UPDATER) {
        emit ReserveCapUpdated(reserveCap, newCap);
        reserveCap = newCap;
    }

    /// @notice Mint kPKR against attested reserves, up to `reserveCap`.
    /// @dev Minting is allowed while paused: issuance is already bounded by the
    ///      attestation cap and pausing must not wedge reserve operations.
    /// @param to Recipient of the newly issued kPKR.
    /// @param amount Amount to mint (6 decimals).
    function mint(address to, uint256 amount) external onlyOwnerOrRoles(KerbRoles.MINTER) {
        if (to == address(0)) revert ZeroAddress();
        uint256 requestedSupply = totalSupply() + amount;
        if (requestedSupply > reserveCap) revert ReserveCapExceeded(requestedSupply, reserveCap);
        _mint(to, amount);
    }

    /// @notice Burn kPKR from `from`, used by the reserve redemption desk.
    /// @dev Burning is allowed while paused so holders can always exit during an
    ///      incident; only peer transfers are frozen.
    /// @param from Account whose kPKR is destroyed.
    /// @param amount Amount to burn (6 decimals).
    function burn(address from, uint256 amount) external onlyOwnerOrRoles(KerbRoles.MINTER) {
        _burn(from, amount);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          PAUSING                           */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @notice Freeze or unfreeze peer-to-peer transfers.
    /// @dev Only transfers where both sides are accounts are blocked. Minting
    ///      (`from == 0`) and burning (`to == 0`) stay open.
    /// @param paused_ New pause state.
    function setPaused(bool paused_) external onlyOwnerOrRoles(KerbRoles.PAUSER) {
        paused = paused_;
        emit PausedSet(paused_);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                      ERC20 INTERNALS                       */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev Block only peer transfers (both endpoints non-zero) while paused;
    ///      mint and burn keep flowing.
    function _beforeTokenTransfer(address from, address to, uint256) internal view override {
        if (paused && from != address(0) && to != address(0)) revert TransfersPaused();
    }
}