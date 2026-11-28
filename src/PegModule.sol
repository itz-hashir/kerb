// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {OwnableRoles} from "solady/auth/OwnableRoles.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {IERC20, IPkrOracle} from "./interfaces/IKerb.sol";

/// @title PegModule — treasury FX desk for instant kPKR <-> USDT
/// @notice Swaps kPKR and USDT at the attested USD/PKR price, minus a bounded spread
///         (`tin` on the USDT -> kPKR side, `tout` on the kPKR -> USDT side). Each
///         direction is paid out of the module's own holdings: it is a liquidity desk,
///         not an issuer.
/// @dev Why inventory-only: kPKR may only come into existence against attested
///      fiat/HQLA reserves (PVARA Reg 34), and never against USDT. If this module could
///      mint, a stale or manipulated push-oracle price would let anyone mint unlimited
///      kPKR against a thin USDT float. Paying from inventory removes both problems:
///      supply is untouched by every swap, and the worst case is that the desk's funded
///      balance runs out (the swap reverts).
///
///      Decimals: USDT and kPKR are both 6-decimal and the oracle is 8-decimal PKR per
///      USD, so:
///        kPKR out (6 dec) = usdtIn * price / 1e8
///        USDT out (6 dec) = kpkrIn * 1e8 / price
///      Both divisions floor in the desk's favour.
///
///      Fees are earned in kind, because the desk keeps the asset it received:
///      - USDT -> kPKR: the desk keeps the full USDT inflow and pays out kPKR worth
///        slightly less, so the surplus is USDT (`feesAccruedUsdt`).
///      - kPKR -> USDT: the desk keeps the full kPKR inflow and pays out USDT worth
///        slightly less, so the surplus is kPKR (`feesAccruedKpkr`).
///      The owner withdraws exactly the accounted surplus with `skim`; inventory used
///      to quote swaps is never exposed to fee collection.
///
///      The oracle's staleness and deviation breakers gate every swap.
contract PegModule is OwnableRoles, ReentrancyGuard {
    using SafeTransferLib for address;

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                       CUSTOM ERRORS                        */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev Swap amount or computed output is zero.
    error ZeroAmount();
    /// @dev A required address argument is the zero address.
    error ZeroAddress();
    /// @dev Fee above the 5% hard bound.
    error InvalidFee(uint256 tin, uint256 tout);
    /// @dev The desk does not hold enough kPKR to pay a USDT -> kPKR swap.
    error InsufficientKpkrInventory(uint256 required, uint256 available);
    /// @dev The desk does not hold enough USDT to pay a kPKR -> USDT swap.
    error InsufficientUsdtInventory(uint256 required, uint256 available);
    /// @dev `fund` was called with a token the desk does not trade.
    error UnsupportedToken(address token);
    /// @dev `skim` found nothing to withdraw.
    error NothingToSkim();

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                           EVENTS                           */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev `seller` sold `usdtIn` USDT and received `kpkrOut` kPKR at `price`.
    event UsdtSold(
        address indexed seller,
        address indexed to,
        uint256 usdtIn,
        uint256 kpkrOut,
        uint256 feeKpkr,
        uint256 price
    );
    /// @dev `buyer` sold `kpkrIn` kPKR and received `usdtOut` USDT at `price`.
    event UsdtBought(
        address indexed buyer,
        address indexed to,
        uint256 kpkrIn,
        uint256 usdtOut,
        uint256 feeUsdt,
        uint256 price
    );
    /// @dev Spread configuration changed.
    event FeesUpdated(uint256 oldTin, uint256 newTin, uint256 oldTout, uint256 newTout);
    /// @dev Inventory was funded into the desk.
    event Funded(address indexed token, address indexed from, uint256 amount);
    /// @dev Owner withdrew surplus (`token`) to `to`.
    event Skimmed(address indexed token, address indexed to, uint256 amount);

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          STORAGE                           */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @dev Basis point denominator.
    uint256 public constant BPS = 10_000;
    /// @dev Hard bound for `tin` and `tout` (5%).
    uint256 public constant MAX_FEE_BPS = 500;
    /// @dev Oracle price scale (8 decimals).
    uint256 public constant PRICE_SCALE = 1e8;

    /// @notice kPKR token (6 decimals), paid out of inventory.
    IERC20 public immutable kpkr;
    /// @notice USDT token (6 decimals), paid out of inventory.
    IERC20 public immutable usdt;
    /// @notice Attested USD/PKR oracle (8 decimals).
    IPkrOracle public immutable oracle;

    /// @notice Fee charged on USDT -> kPKR, in basis points.
    uint256 public tin;
    /// @notice Fee charged on kPKR -> USDT, in basis points.
    uint256 public tout;
    /// @notice USDT spread earned and claimable by the owner via `skim` (6 decimals).
    uint256 public feesAccruedUsdt;
    /// @notice kPKR spread earned and claimable by the owner via `skim` (6 decimals).
    uint256 public feesAccruedKpkr;

    /// @param kpkr_ kPKR token the desk quotes against.
    /// @param usdt_ USDT token the desk quotes against.
    /// @param oracle_ Attested USD/PKR oracle.
    constructor(IERC20 kpkr_, IERC20 usdt_, IPkrOracle oracle_) {
        if (address(kpkr_) == address(0) || address(usdt_) == address(0) || address(oracle_) == address(0)) {
            revert ZeroAddress();
        }
        _initializeOwner(msg.sender);
        kpkr = kpkr_;
        usdt = usdt_;
        oracle = oracle_;
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          SWAPS                             */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @notice Sell USDT into the desk for kPKR, paid from the desk's kPKR inventory.
    /// @param usdtIn USDT in (6 decimals). The caller must have approved this module.
    /// @param to Recipient of the kPKR.
    /// @return kpkrOut kPKR paid out, after the `tin` spread.
    function sellUsdt(uint256 usdtIn, address to) external nonReentrant returns (uint256 kpkrOut) {
        if (usdtIn == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();

        uint256 p = oracle.price();

        uint256 gross = (usdtIn * p) / PRICE_SCALE;
        uint256 fee = (gross * tin) / BPS;
        kpkrOut = gross - fee;
        if (kpkrOut == 0) revert ZeroAmount();

        uint256 available = kpkr.balanceOf(address(this));
        if (kpkrOut > available) revert InsufficientKpkrInventory(kpkrOut, available);

        // Surplus USDT the desk keeps: the inflow minus the USDT value it pays out.
        feesAccruedUsdt += usdtIn - ((kpkrOut * PRICE_SCALE) / p);

        address(usdt).safeTransferFrom(msg.sender, address(this), usdtIn);
        address(kpkr).safeTransfer(to, kpkrOut);

        emit UsdtSold(msg.sender, to, usdtIn, kpkrOut, fee, p);
    }

    /// @notice Sell kPKR into the desk for USDT, paid from the desk's USDT inventory.
    /// @param kpkrIn kPKR in (6 decimals). The caller must have approved this module.
    /// @param to Recipient of the USDT.
    /// @return usdtOut USDT paid out, after the `tout` spread.
    function buyUsdt(uint256 kpkrIn, address to) external nonReentrant returns (uint256 usdtOut) {
        if (kpkrIn == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();

        uint256 p = oracle.price();

        uint256 gross = (kpkrIn * PRICE_SCALE) / p;
        uint256 fee = (gross * tout) / BPS;
        usdtOut = gross - fee;
        if (usdtOut == 0) revert ZeroAmount();

        uint256 available = usdt.balanceOf(address(this));
        if (usdtOut > available) revert InsufficientUsdtInventory(usdtOut, available);

        // Surplus kPKR the desk keeps: the inflow minus the kPKR value it pays out.
        feesAccruedKpkr += kpkrIn - ((usdtOut * p) / PRICE_SCALE);

        address(kpkr).safeTransferFrom(msg.sender, address(this), kpkrIn);
        address(usdt).safeTransfer(to, usdtOut);

        emit UsdtBought(msg.sender, to, kpkrIn, usdtOut, fee, p);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                        ADMIN & SKIM                        */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @notice Set both swap spreads. Owner only, each bounded by `MAX_FEE_BPS`.
    /// @param newTin Fee on USDT -> kPKR, in basis points.
    /// @param newTout Fee on kPKR -> USDT, in basis points.
    function setFees(uint256 newTin, uint256 newTout) external onlyOwner {
        if (newTin > MAX_FEE_BPS || newTout > MAX_FEE_BPS) revert InvalidFee(newTin, newTout);
        emit FeesUpdated(tin, newTin, tout, newTout);
        tin = newTin;
        tout = newTout;
    }

    /// @notice Fund the desk with inventory. Owner only.
    /// @dev The owner must approve this module first. Only the two traded tokens are
    ///      accepted so inventory accounting can never be confused by junk tokens.
    /// @param token kPKR or USDT.
    /// @param amount Amount to pull from the caller.
    function fund(address token, uint256 amount) external onlyOwner nonReentrant {
        if (amount == 0) revert ZeroAmount();
        if (token != address(kpkr) && token != address(usdt)) revert UnsupportedToken(token);
        token.safeTransferFrom(msg.sender, address(this), amount);
        emit Funded(token, msg.sender, amount);
    }

    /// @notice Withdraw accumulated fees or stray tokens. Owner only.
    /// @dev For kPKR and USDT only the accounted fee surplus may be withdrawn, so the
    ///      inventory that quotes swaps cannot be pulled out through `skim`. Any other
    ///      token (accidental transfer) is swept in full.
    /// @param token Token to withdraw.
    /// @param to Recipient.
    function skim(address token, address to) external onlyOwner nonReentrant {
        if (to == address(0)) revert ZeroAddress();

        uint256 amount;
        if (token == address(usdt)) {
            amount = feesAccruedUsdt;
            uint256 balance = usdt.balanceOf(address(this));
            if (amount > balance) {
                amount = balance;
                feesAccruedUsdt = 0;
            } else {
                feesAccruedUsdt -= amount;
            }
        } else if (token == address(kpkr)) {
            amount = feesAccruedKpkr;
            uint256 balance = kpkr.balanceOf(address(this));
            if (amount > balance) {
                amount = balance;
                feesAccruedKpkr = 0;
            } else {
                feesAccruedKpkr -= amount;
            }
        } else {
            amount = IERC20(token).balanceOf(address(this));
        }

        if (amount == 0) revert NothingToSkim();
        token.safeTransfer(to, amount);
        emit Skimmed(token, to, amount);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          VIEWS                             */
    /*.•°:°.´+˚.°:°.´:•˚°.*°.˚:*.´+°.•°:°.´:•˚°.*°.˚:*.´+°.•°*/

    /// @notice Inventory currently available to quote swaps.
    /// @return kpkrBalance kPKR held by the desk (pays USDT -> kPKR).
    /// @return usdtBalance USDT held by the desk (pays kPKR -> USDT).
    function inventory() external view returns (uint256 kpkrBalance, uint256 usdtBalance) {
        return (kpkr.balanceOf(address(this)), usdt.balanceOf(address(this)));
    }
}