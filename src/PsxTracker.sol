// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "solady/tokens/ERC20.sol";
import {OwnableRoles} from "solady/auth/OwnableRoles.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {IPsxReserve, KerbRoles} from "./interfaces/IKerb.sol";

/// @title PsxTracker
/// @notice xStocks-style tokenized Pakistan Stock Exchange share (e.g. `xOGDC`).
/// @dev Mirrors the Backed/xStocks model:
///      - 18-decimal ERC20 representing one listed share (1:1 with the custodied underlying).
///      - Primary market (mint/redeem) is restricted to Authorized Participants holding
///        `KerbRoles.AP`, the on-chain KYC/whitelist gate. Secondary transfers are
///        permissionless, like a normal ERC20.
///      - Chainlink-style proof of reserve: `attestedReserve` is set by the owner/UPDATER and
///        minting is capped by it.
///      - Dividends accrue through a rebasing `multiplier` (1e18 = 1.0): balances and total
///        supply are reported in display units (`raw * multiplier / 1e18`), while internal
///        accounting and every transfer operate on raw share units. This is a value-accrual
///        rebase: each token claim on more underlying as dividends are reinvested.
///
///      Rounding: display -> raw conversions round down, so a transfer or mint can move up to
///      one raw wei less than the requested display amount. Conservation is exact in raw
///      units, and the receiver is credited exactly what the sender is debited.
///
///      Events: the inherited ERC-20 `Transfer`/`Approval` events report raw share units.
///      Integrators should use `balanceOf`/`totalSupply` for display (multiplier-adjusted)
///      amounts. `transfer`/`transferFrom`/`approve` inputs are display units.
contract PsxTracker is ERC20, OwnableRoles, IPsxReserve {
    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                       CUSTOM ERRORS                        */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @dev Mint/redeem amount is below one raw share unit.
    error ZeroShares();

    /// @dev Minting would push supply past `attestedReserve`.
    error ReserveExceeded();

    /// @dev Dividend bps is zero or above `MAX_DIVIDEND_BPS`.
    error InvalidBps();

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                           EVENTS                           */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Emitted when the attested custody reserve changes.
    event AttestedReserveSet(uint256 reserve);

    /// @notice Emitted when the dividend multiplier is raised.
    event DividendDistributed(uint256 bps, uint256 newMultiplier);

    /// @notice Emitted when an AP mints shares into the primary market.
    event SharesMinted(address indexed to, uint256 shares);

    /// @notice Emitted when an AP redeems shares from the primary market.
    event SharesRedeemed(address indexed from, uint256 shares);

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                         CONSTANTS                          */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Fixed-point scale of `multiplier` (1.0 = 1e18).
    uint256 public constant MULTIPLIER_SCALE = 1e18;

    /// @notice Basis-point denominator for dividend distributions.
    uint256 public constant BPS_DENOMINATOR = 10_000;

    /// @notice Maximum single dividend distribution: 100% of current value.
    uint256 public constant MAX_DIVIDEND_BPS = 10_000;

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          STORAGE                           */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @inheritdoc IPsxReserve
    /// @dev Denominated in display share units (18 decimals). Must cover `totalSupply()`.
    uint256 public override attestedReserve;

    /// @notice Value accrual per raw share, 1e18 = 1.0. Only ever increases.
    uint256 public multiplier;

    string private _name;
    string private _symbol;

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                        CONSTRUCTION                        */
    /*.•°:°.´+˚.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/

    /// @param symbol_ Tracker symbol, e.g. "xOGDC". The name is derived from it.
    constructor(string memory symbol_) {
        _name = string.concat("Kerb xStock ", symbol_);
        _symbol = symbol_;
        multiplier = MULTIPLIER_SCALE;
        _initializeOwner(msg.sender);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                      ERC20 METADATA                        */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Tracker name, derived from the symbol.
    function name() public view override returns (string memory) {
        return _name;
    }

    /// @notice Tracker symbol, e.g. "xOGDC".
    function symbol() public view override returns (string memory) {
        return _symbol;
    }

    /// @inheritdoc ERC20
    function decimals() public pure override returns (uint8) {
        return 18;
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                    REBASING ACCOUNTING                     */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @inheritdoc ERC20
    /// @notice Display balance: raw shares scaled by `multiplier`.
    function balanceOf(address owner) public view override returns (uint256) {
        return _toDisplay(super.balanceOf(owner));
    }

    /// @inheritdoc ERC20
    /// @notice Display supply: raw shares scaled by `multiplier`.
    function totalSupply() public view override returns (uint256) {
        return _toDisplay(super.totalSupply());
    }

    /// @notice Raw (unscaled) share balance, the internal accounting unit.
    function rawBalanceOf(address owner) public view returns (uint256) {
        return super.balanceOf(owner);
    }

    /// @notice Raw (unscaled) share supply, the internal accounting unit.
    function rawTotalSupply() public view returns (uint256) {
        return super.totalSupply();
    }

    /// @notice Convert a display amount into raw share units (rounded down).
    function toRawShares(uint256 amount) public view returns (uint256) {
        return _toRaw(amount);
    }

    /// @notice Convert raw share units into a display amount (rounded down).
    function toDisplayAmount(uint256 rawAmount) public view returns (uint256) {
        return _toDisplay(rawAmount);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                   PERMISSIONLESS TRANSFERS                 */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @inheritdoc ERC20
    /// @notice Secondary transfer of a display amount. Permissionless.
    function transfer(address to, uint256 amount) public override returns (bool) {
        uint256 raw = _toRaw(amount);
        if (raw == 0 && amount != 0) revert ZeroShares();
        _transfer(msg.sender, to, raw);
        return true;
    }

    /// @inheritdoc ERC20
    /// @notice Secondary transferFrom of a display amount. Permissionless; allowance is in
    ///         display units and is spent at the requested display amount.
    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        uint256 raw = _toRaw(amount);
        if (raw == 0 && amount != 0) revert ZeroShares();
        _spendAllowance(from, msg.sender, amount);
        _transfer(from, to, raw);
        return true;
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                   AP-GATED PRIMARY MARKET                  */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Mint display `shares` to `to`. AP only (xStocks-style KYC/whitelist).
    /// @dev Reverts if the resulting display supply would exceed `attestedReserve`.
    /// @param to Recipient of the newly minted shares.
    /// @param shares Display share amount to mint (18 decimals).
    function mint(address to, uint256 shares) external onlyRoles(KerbRoles.AP) {
        uint256 reserve = attestedReserve;
        if (shares > reserve) revert ReserveExceeded();
        if (totalSupply() > reserve - shares) revert ReserveExceeded();

        uint256 raw = _toRaw(shares);
        if (raw == 0) revert ZeroShares();
        _mint(to, raw);

        emit SharesMinted(to, shares);
    }

    /// @notice Burn display `shares` from `from`. AP only; the AP redeems on behalf of holders.
    /// @param from Account whose shares are burned (the custodied underlying is released
    ///        off-chain by the AP).
    /// @param shares Display share amount to redeem (18 decimals).
    function redeem(address from, uint256 shares) external onlyRoles(KerbRoles.AP) {
        uint256 raw = _toRaw(shares);
        if (raw == 0) revert ZeroShares();
        _burn(from, raw);

        emit SharesRedeemed(from, shares);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                    DIVIDENDS / RESERVES                    */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Raise `multiplier` by `bps` to reflect reinvested dividends.
    /// @dev Owner or UPDATER. Because this rebases every balance up, the raised display supply
    ///      must already be covered by `attestedReserve` (the custodian attests the reinvested
    ///      shares first); otherwise the proof-of-reserve invariant would break.
    /// @param bps Increase in basis points of the current multiplier (1..MAX_DIVIDEND_BPS).
    function distributeDividend(uint256 bps) external onlyOwnerOrRoles(KerbRoles.UPDATER) {
        if (bps == 0 || bps > MAX_DIVIDEND_BPS) revert InvalidBps();

        uint256 newMultiplier =
            multiplier + FixedPointMathLib.fullMulDiv(multiplier, bps, BPS_DENOMINATOR);
        uint256 supplyAfter =
            FixedPointMathLib.fullMulDiv(super.totalSupply(), newMultiplier, MULTIPLIER_SCALE);
        if (supplyAfter > attestedReserve) revert ReserveExceeded();

        multiplier = newMultiplier;
        emit DividendDistributed(bps, newMultiplier);
    }

    /// @notice Attest the underlying shares held in custody for this tracker.
    /// @dev Owner or UPDATER. Denominated in display share units (18 decimals). May be lowered
    ///      below the current supply (e.g. a redemption in progress); minting then reverts
    ///      until supply is back under the reserve.
    /// @param reserve Attested underlying share units.
    function setAttestedReserve(uint256 reserve) external onlyOwnerOrRoles(KerbRoles.UPDATER) {
        attestedReserve = reserve;
        emit AttestedReserveSet(reserve);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                      INTERNAL HELPERS                      */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @dev Display amount -> raw share units, rounded down.
    function _toRaw(uint256 amount) internal view returns (uint256) {
        return FixedPointMathLib.fullMulDiv(amount, MULTIPLIER_SCALE, multiplier);
    }

    /// @dev Raw share units -> display amount, rounded down.
    function _toDisplay(uint256 rawAmount) internal view returns (uint256) {
        return FixedPointMathLib.fullMulDiv(rawAmount, multiplier, MULTIPLIER_SCALE);
    }
}
