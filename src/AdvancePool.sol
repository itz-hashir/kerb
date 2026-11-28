// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC4626} from "solady/tokens/ERC4626.sol";
import {OwnableRoles} from "solady/auth/OwnableRoles.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

import {IAdvanceHook, IERC20, KerbRoles} from "./interfaces/IKerb.sol";

/// @title AdvancePool
/// @notice kPKR-denominated ERC4626 lending vault that funds freelancer advances against
///         attested pending-payout credit lines, Payoneer Capital Advance style.
/// @dev Lenders deposit kPKR and receive shares. A freelancer with an owner/UPDATER-attested
///      credit line may draw kPKR up to that line minus what is outstanding. A flat fee
///      (`feeBps` of the drawn amount) is withheld up front and booked as vault yield, so the
///      share price rises for lenders immediately. Advances repay manually via {repay} or
///      automatically when the freelancer's BatchFX conversion settles, through
///      {IAdvanceHook-onSettle}.
///
///      Accounting: `totalAssets()` is idle kPKR plus the face value of outstanding advances.
///      Because the gross advance is booked as a receivable while only the net amount leaves
///      the vault, the fee accrues to lenders at draw time. Withdrawals are therefore limited
///      to idle liquidity ({maxWithdraw}/{maxRedeem}); lenders cannot exit against receivables
///      that have not settled yet.
contract AdvancePool is ERC4626, OwnableRoles, ReentrancyGuard, IAdvanceHook {
    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                       CUSTOM ERRORS                        */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @dev The amount must be greater than zero.
    error ZeroAmount();

    /// @dev `feeBps` is above `MAX_FEE_BPS`.
    error FeeTooHigh();

    /// @dev The draw would push the freelancer past their attested credit line.
    error CreditLineExceeded();

    /// @dev The vault does not hold enough idle kPKR to fund the advance.
    error InsufficientLiquidity();

    /// @dev `onSettle` was called by an address other than `hookCaller`.
    error NotHookCaller();

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                           EVENTS                           */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Emitted when the flat advance fee changes.
    event FeeBpsSet(uint256 feeBps);

    /// @notice Emitted when the BatchFX settlement hook caller changes.
    event HookCallerSet(address indexed hookCaller);

    /// @notice Emitted when a freelancer's attested credit line changes.
    event CreditLineSet(address indexed freelancer, uint256 limit);

    /// @notice Emitted when a freelancer draws an advance.
    event AdvanceDrawn(address indexed freelancer, uint256 amount, uint256 fee, uint256 net);

    /// @notice Emitted when a freelancer repays an advance (manually or via settlement).
    event AdvanceRepaid(address indexed freelancer, uint256 amount, bool viaSettlement);

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                         CONSTANTS                          */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Basis-point denominator used for the flat advance fee.
    uint256 public constant BPS_DENOMINATOR = 10_000;

    /// @notice Maximum flat advance fee: 10% of the drawn amount.
    uint256 public constant MAX_FEE_BPS = 1_000;

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          STORAGE                           */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice The kPKR token lent by the vault.
    address public immutable kpkr;

    /// @notice Flat fee charged on each advance, in basis points of the drawn amount.
    uint256 public feeBps;

    /// @notice BatchFX (or other settlement module) allowed to auto-repay advances.
    address public hookCaller;

    /// @notice Attested credit line per freelancer (gross kPKR they may owe at once).
    mapping(address freelancer => uint256 limit) public creditLine;

    /// @notice Gross kPKR currently owed per freelancer.
    mapping(address freelancer => uint256 owed) public outstanding;

    /// @notice Sum of all outstanding advances (face value, included in {totalAssets}).
    uint256 public totalOutstanding;

    /// @dev Cached decimals of the kPKR underlying.
    uint8 private immutable _ASSET_DECIMALS;

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                        CONSTRUCTION                        */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @param kpkr_ kPKR token (6 decimals) used as the vault asset.
    constructor(address kpkr_) {
        kpkr = kpkr_;
        (bool ok, uint8 assetDecimals) = _tryGetAssetDecimals(kpkr_);
        _ASSET_DECIMALS = ok ? assetDecimals : 18;
        _initializeOwner(msg.sender);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                       ERC20 / ERC4626                       */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @inheritdoc ERC4626
    function asset() public view override returns (address) {
        return kpkr;
    }

    /// @notice Vault share token name.
    function name() public pure override returns (string memory) {
        return "Kerb Advance Pool";
    }

    /// @notice Vault share token symbol.
    function symbol() public pure override returns (string memory) {
        return "kADV";
    }

    /// @dev Vault shares inherit the kPKR (6) decimals.
    function _underlyingDecimals() internal view override returns (uint8) {
        return _ASSET_DECIMALS;
    }

    /// @notice Idle kPKR held by the vault, i.e. what can be lent out or withdrawn now.
    function idleLiquidity() public view returns (uint256) {
        return SafeTransferLib.balanceOf(kpkr, address(this));
    }

    /// @notice Remaining borrowing capacity of a freelancer.
    function availableCredit(address freelancer) public view returns (uint256) {
        uint256 line = creditLine[freelancer];
        uint256 owed = outstanding[freelancer];
        return line > owed ? line - owed : 0;
    }

    /// @inheritdoc ERC4626
    /// @dev Idle kPKR plus the face value of outstanding advances, so withheld fees accrue to
    ///      lenders as soon as an advance is drawn.
    function totalAssets() public view override returns (uint256) {
        return idleLiquidity() + totalOutstanding;
    }

    /// @inheritdoc ERC4626
    /// @dev Capped by idle liquidity: receivables cannot be withdrawn before they settle.
    function maxWithdraw(address owner) public view override returns (uint256) {
        uint256 entitled = super.maxWithdraw(owner);
        uint256 idle = idleLiquidity();
        return entitled < idle ? entitled : idle;
    }

    /// @inheritdoc ERC4626
    /// @dev Capped by idle liquidity: receivables cannot be redeemed before they settle.
    function maxRedeem(address owner) public view override returns (uint256) {
        uint256 entitled = super.maxRedeem(owner);
        uint256 idleShares = convertToShares(idleLiquidity());
        return entitled < idleShares ? entitled : idleShares;
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                    ERC4626 (REENTRANCY)                    */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @inheritdoc ERC4626
    function deposit(uint256 assets, address receiver) public override nonReentrant returns (uint256) {
        return super.deposit(assets, receiver);
    }

    /// @inheritdoc ERC4626
    function mint(uint256 shares, address receiver) public override nonReentrant returns (uint256) {
        return super.mint(shares, receiver);
    }

    /// @inheritdoc ERC4626
    function withdraw(uint256 assets, address receiver, address owner)
        public
        override
        nonReentrant
        returns (uint256)
    {
        return super.withdraw(assets, receiver, owner);
    }

    /// @inheritdoc ERC4626
    function redeem(uint256 shares, address receiver, address owner)
        public
        override
        nonReentrant
        returns (uint256)
    {
        return super.redeem(shares, receiver, owner);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          ADVANCES                          */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Draw a kPKR advance against the caller's attested credit line.
    /// @dev The caller owes the gross `amount`; `feeBps` of it is withheld and stays in the
    ///      vault as lender yield, so `amount - fee` kPKR is transferred to the caller.
    /// @param amount Gross advance size in kPKR (6 decimals).
    /// @return net kPKR actually transferred to the caller.
    function drawAdvance(uint256 amount) external nonReentrant returns (uint256 net) {
        if (amount == 0) revert ZeroAmount();
        if (outstanding[msg.sender] + amount > creditLine[msg.sender]) revert CreditLineExceeded();

        uint256 fee = FixedPointMathLib.fullMulDiv(amount, feeBps, BPS_DENOMINATOR);
        net = amount - fee;
        if (idleLiquidity() < net) revert InsufficientLiquidity();

        outstanding[msg.sender] += amount;
        totalOutstanding += amount;
        SafeTransferLib.safeTransfer(kpkr, msg.sender, net);

        emit AdvanceDrawn(msg.sender, amount, fee, net);
    }

    /// @notice Manually repay up to the caller's outstanding advance.
    /// @dev Pulls `min(amount, outstanding[msg.sender])` kPKR from the caller. Overpaying is
    ///      capped rather than reverting; a caller with no debt pays nothing.
    /// @param amount Maximum kPKR to repay.
    /// @return paid kPKR actually pulled and applied to the debt.
    function repay(uint256 amount) external nonReentrant returns (uint256 paid) {
        if (amount == 0) revert ZeroAmount();
        uint256 owed = outstanding[msg.sender];
        paid = amount < owed ? amount : owed;
        if (paid == 0) return 0;

        outstanding[msg.sender] = owed - paid;
        totalOutstanding -= paid;
        SafeTransferLib.safeTransferFrom(kpkr, msg.sender, address(this), paid);

        emit AdvanceRepaid(msg.sender, paid, false);
    }

    /// @inheritdoc IAdvanceHook
    /// @notice Auto-repay `user`'s advance out of the kPKR settlement BatchFX is delivering.
    /// @dev Only `hookCaller` (BatchFX) may call. BatchFX must have approved this pool for the
    ///      kPKR it holds: the pool pulls up to `min(outstanding[user], amount, allowance)` of
    ///      kPKR from `msg.sender`. Tokens other than kPKR are not honored and return 0, so a
    ///      multi-token settlement never reverts because of this hook.
    /// @param user Freelancer whose advance should be repaid.
    /// @param token Settlement token; only kPKR is honored.
    /// @param amount kPKR being delivered to `user` by the settlement.
    /// @return taken kPKR pulled from `msg.sender` and applied to the debt.
    function onSettle(address user, address token, uint256 amount)
        external
        override
        nonReentrant
        returns (uint256 taken)
    {
        if (msg.sender != hookCaller) revert NotHookCaller();
        if (token != kpkr || amount == 0) return 0;

        uint256 owed = outstanding[user];
        if (owed == 0) return 0;

        uint256 want = amount < owed ? amount : owed;
        uint256 allowed = IERC20(kpkr).allowance(msg.sender, address(this));
        taken = want < allowed ? want : allowed;
        if (taken == 0) return 0;

        outstanding[user] = owed - taken;
        totalOutstanding -= taken;
        SafeTransferLib.safeTransferFrom(kpkr, msg.sender, address(this), taken);

        emit AdvanceRepaid(user, taken, true);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                           ADMIN                            */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Attest a freelancer's pending-payout credit line.
    /// @dev Owner or UPDATER. Lowering the line below what is already outstanding is allowed
    ///      (it only blocks new draws) so a deteriorating attestation can be reflected at once.
    /// @param freelancer Freelancer whose limit is being attested.
    /// @param limit Gross kPKR the freelancer may owe at once.
    function setCreditLine(address freelancer, uint256 limit)
        external
        onlyOwnerOrRoles(KerbRoles.UPDATER)
    {
        creditLine[freelancer] = limit;
        emit CreditLineSet(freelancer, limit);
    }

    /// @notice Set the flat advance fee.
    /// @param newFeeBps Fee in basis points of the drawn amount; at most `MAX_FEE_BPS`.
    function setFeeBps(uint256 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_FEE_BPS) revert FeeTooHigh();
        feeBps = newFeeBps;
        emit FeeBpsSet(newFeeBps);
    }

    /// @notice Set the settlement module allowed to auto-repay advances.
    /// @param newHookCaller BatchFX (or compatible) address; zero disables auto-repayment.
    function setHookCaller(address newHookCaller) external onlyOwner {
        hookCaller = newHookCaller;
        emit HookCallerSet(newHookCaller);
    }
}
