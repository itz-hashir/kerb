// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "solady/tokens/ERC20.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

/// @title KerbPair: open liquidity pool between one asset and kPKR
/// @notice Anyone can deposit both tokens and receive pool shares. Every swap pays a 0.30% fee
///         that stays in the pool, so each share is worth more over time. Shares can be redeemed
///         for the holder's slice of both tokens at any moment.
/// @dev Constant-product pool (x * y >= k). Works with any token decimals, so it can pair kPKR (6)
///      with AVAX (18), tokenized metals (18) or tokenized stocks (18). Reserves are tracked
///      internally, so tokens sent straight to the contract cannot move the price. Amounts are
///      measured by balance difference, so tokens that round on transfer (the rebasing xStocks)
///      cannot leave the pool short. A stock dividend raises the pool's balance above its tracked
///      reserve; anyone can call `sync()` to credit it to the liquidity providers.
///      The first depositor sets the starting price; `MINIMUM_LIQUIDITY` shares are locked forever
///      so the share price cannot be inflated. There is no owner, no admin and no mint path.
contract KerbPair is ERC20, ReentrancyGuard {
    using SafeTransferLib for address;

    error ZeroAmount();
    error ZeroAddress();
    error InsufficientLiquidity();
    error Slippage(uint256 got, uint256 minimum);
    error UnknownToken(address token);

    event LiquidityAdded(address indexed provider, uint256 assetIn, uint256 kpkrIn, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 assetOut, uint256 kpkrOut, uint256 shares);
    event Swap(address indexed trader, address indexed tokenIn, uint256 amountIn, uint256 amountOut, address to);
    event Sync(uint256 reserveAsset, uint256 reserveKpkr);

    uint256 public constant FEE_BPS = 30;
    uint256 public constant MINIMUM_LIQUIDITY = 1_000;

    address public immutable asset;
    address public immutable kpkr;

    uint256 public reserveAsset;
    uint256 public reserveKpkr;

    string private _label;

    /// @param label Short name of the asset, e.g. "Gold". Shown in wallets as "Kerb Gold/PKR Pool Share".
    constructor(address asset_, address kpkr_, string memory label) {
        if (asset_ == address(0) || kpkr_ == address(0) || asset_ == kpkr_) revert ZeroAddress();
        asset = asset_;
        kpkr = kpkr_;
        _label = label;
    }

    function name() public view override returns (string memory) {
        return string.concat("Kerb ", _label, "/PKR Pool Share");
    }

    function symbol() public pure override returns (string memory) {
        return "kLP";
    }

    function decimals() public pure override returns (uint8) {
        return 18;
    }

    /*//////////////////////////////////////////////////////////////
                               ADD / REMOVE
    //////////////////////////////////////////////////////////////*/

    /// @notice Deposit up to `maxAsset` and `maxKpkr` at the pool's current ratio.
    /// @dev Only the amounts that match the ratio are pulled; the rest stays with the caller.
    ///      The first deposit sets the ratio and uses both amounts in full.
    function addLiquidity(uint256 maxAsset, uint256 maxKpkr, uint256 minShares, address to)
        external
        nonReentrant
        returns (uint256 assetUsed, uint256 kpkrUsed, uint256 shares)
    {
        if (to == address(0)) revert ZeroAddress();
        if (maxAsset == 0 || maxKpkr == 0) revert ZeroAmount();

        uint256 rA = reserveAsset;
        uint256 rK = reserveKpkr;
        uint256 supply = totalSupply();

        if (supply == 0) {
            assetUsed = maxAsset;
            kpkrUsed = maxKpkr;
        } else {
            uint256 kpkrOptimal = maxAsset * rK / rA;
            if (kpkrOptimal <= maxKpkr) {
                assetUsed = maxAsset;
                kpkrUsed = kpkrOptimal;
            } else {
                assetUsed = maxKpkr * rA / rK;
                kpkrUsed = maxKpkr;
            }
        }
        if (assetUsed == 0 || kpkrUsed == 0) revert InsufficientLiquidity();

        uint256 gotAsset = _pull(asset, assetUsed);
        uint256 gotKpkr = _pull(kpkr, kpkrUsed);

        if (supply == 0) {
            shares = FixedPointMathLib.sqrt(gotAsset * gotKpkr);
            if (shares <= MINIMUM_LIQUIDITY) revert InsufficientLiquidity();
            shares -= MINIMUM_LIQUIDITY;
            _mint(address(0xdead), MINIMUM_LIQUIDITY);
        } else {
            shares = FixedPointMathLib.min(gotAsset * supply / rA, gotKpkr * supply / rK);
        }
        if (shares == 0) revert InsufficientLiquidity();
        if (shares < minShares) revert Slippage(shares, minShares);

        reserveAsset = rA + gotAsset;
        reserveKpkr = rK + gotKpkr;
        _mint(to, shares);

        emit LiquidityAdded(to, gotAsset, gotKpkr, shares);
        return (gotAsset, gotKpkr, shares);
    }

    /// @notice Burn `shares` and receive the matching slice of both tokens.
    function removeLiquidity(uint256 shares, uint256 minAsset, uint256 minKpkr, address to)
        external
        nonReentrant
        returns (uint256 assetOut, uint256 kpkrOut)
    {
        if (to == address(0)) revert ZeroAddress();
        if (shares == 0) revert ZeroAmount();

        uint256 supply = totalSupply();
        assetOut = shares * reserveAsset / supply;
        kpkrOut = shares * reserveKpkr / supply;
        if (assetOut == 0 || kpkrOut == 0) revert InsufficientLiquidity();
        if (assetOut < minAsset) revert Slippage(assetOut, minAsset);
        if (kpkrOut < minKpkr) revert Slippage(kpkrOut, minKpkr);

        _burn(msg.sender, shares);
        asset.safeTransfer(to, assetOut);
        kpkr.safeTransfer(to, kpkrOut);
        _syncReserves();

        emit LiquidityRemoved(msg.sender, assetOut, kpkrOut, shares);
    }

    /*//////////////////////////////////////////////////////////////
                                  SWAP
    //////////////////////////////////////////////////////////////*/

    /// @notice Sell exactly `amountIn` of `tokenIn` (the asset or kPKR) for the other token.
    function swapExactIn(address tokenIn, uint256 amountIn, uint256 minOut, address to)
        external
        nonReentrant
        returns (uint256 amountOut)
    {
        if (to == address(0)) revert ZeroAddress();
        if (amountIn == 0) revert ZeroAmount();
        bool assetIn = tokenIn == asset;
        if (!assetIn && tokenIn != kpkr) revert UnknownToken(tokenIn);

        (uint256 rIn, uint256 rOut) = assetIn ? (reserveAsset, reserveKpkr) : (reserveKpkr, reserveAsset);
        uint256 got = _pull(tokenIn, amountIn);
        amountOut = quoteOut(got, rIn, rOut);
        if (amountOut == 0) revert InsufficientLiquidity();
        if (amountOut < minOut) revert Slippage(amountOut, minOut);

        (assetIn ? kpkr : asset).safeTransfer(to, amountOut);
        _syncReserves();

        emit Swap(msg.sender, tokenIn, got, amountOut, to);
    }

    /// @notice Output for `amountIn` against reserves `rIn` / `rOut`, fee included.
    function quoteOut(uint256 amountIn, uint256 rIn, uint256 rOut) public pure returns (uint256) {
        if (rIn == 0 || rOut == 0) return 0;
        uint256 inWithFee = amountIn * (10_000 - FEE_BPS);
        return inWithFee * rOut / (rIn * 10_000 + inWithFee);
    }

    /// @notice Convenience quote for the current reserves.
    function quote(address tokenIn, uint256 amountIn) external view returns (uint256) {
        if (tokenIn == asset) return quoteOut(amountIn, reserveAsset, reserveKpkr);
        if (tokenIn == kpkr) return quoteOut(amountIn, reserveKpkr, reserveAsset);
        revert UnknownToken(tokenIn);
    }

    function reserves() external view returns (uint256, uint256) {
        return (reserveAsset, reserveKpkr);
    }

    /// @notice Credit any balance above the tracked reserves (e.g. a stock dividend) to the pool.
    /// @dev Permissionless. It can only raise or lower reserves to what the pool really holds.
    function sync() external nonReentrant {
        _syncReserves();
    }

    /*//////////////////////////////////////////////////////////////
                                INTERNAL
    //////////////////////////////////////////////////////////////*/

    /// @dev Pull `amount` from the caller and return what actually arrived.
    function _pull(address token, uint256 amount) internal returns (uint256 received) {
        uint256 before = SafeTransferLib.balanceOf(token, address(this));
        token.safeTransferFrom(msg.sender, address(this), amount);
        received = SafeTransferLib.balanceOf(token, address(this)) - before;
    }

    function _syncReserves() internal {
        reserveAsset = SafeTransferLib.balanceOf(asset, address(this));
        reserveKpkr = SafeTransferLib.balanceOf(kpkr, address(this));
        emit Sync(reserveAsset, reserveKpkr);
    }
}
