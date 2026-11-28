// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "solady/tokens/ERC20.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";

/// @title KerbPool: open kPKR/USDT liquidity pool
/// @notice Anyone can deposit both tokens and receive LP shares. Every swap pays a 0.30%
///         fee that stays in the pool, so each share is worth more over time. Shares can be
///         redeemed for the holder's slice of both tokens at any moment.
/// @dev Constant-product pool (x * y >= k), both tokens 6 decimals. Reserves are tracked
///      internally, so tokens sent straight to the contract cannot move the price. The first
///      depositor sets the starting price; `MINIMUM_LIQUIDITY` shares are locked forever so
///      the share price cannot be inflated. There is no owner, no admin and no mint path.
contract KerbPool is ERC20, ReentrancyGuard {
    using SafeTransferLib for address;

    error ZeroAmount();
    error ZeroAddress();
    error InsufficientLiquidity();
    error Slippage(uint256 got, uint256 minimum);
    error UnknownToken(address token);

    event LiquidityAdded(address indexed provider, uint256 kpkrIn, uint256 usdtIn, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 kpkrOut, uint256 usdtOut, uint256 shares);
    event Swap(address indexed trader, address indexed tokenIn, uint256 amountIn, uint256 amountOut, address to);

    uint256 public constant FEE_BPS = 30;
    uint256 public constant MINIMUM_LIQUIDITY = 1_000;

    address public immutable kpkr;
    address public immutable usdt;

    uint256 public reserveKpkr;
    uint256 public reserveUsdt;

    constructor(address kpkr_, address usdt_) {
        if (kpkr_ == address(0) || usdt_ == address(0)) revert ZeroAddress();
        kpkr = kpkr_;
        usdt = usdt_;
    }

    function name() public pure override returns (string memory) {
        return "Kerb PKR/USDT Pool Share";
    }

    function symbol() public pure override returns (string memory) {
        return "kLP";
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    /*//////////////////////////////////////////////////////////////
                               ADD / REMOVE
    //////////////////////////////////////////////////////////////*/

    /// @notice Deposit up to `maxKpkr` and `maxUsdt` at the pool's current ratio.
    /// @dev Only the amounts that match the ratio are pulled; the rest stays with the caller.
    ///      The first deposit sets the ratio and uses both amounts in full.
    function addLiquidity(uint256 maxKpkr, uint256 maxUsdt, uint256 minShares, address to)
        external
        nonReentrant
        returns (uint256 kpkrUsed, uint256 usdtUsed, uint256 shares)
    {
        if (to == address(0)) revert ZeroAddress();
        if (maxKpkr == 0 || maxUsdt == 0) revert ZeroAmount();

        uint256 rK = reserveKpkr;
        uint256 rU = reserveUsdt;
        uint256 supply = totalSupply();

        if (supply == 0) {
            kpkrUsed = maxKpkr;
            usdtUsed = maxUsdt;
            shares = FixedPointMathLib.sqrt(kpkrUsed * usdtUsed);
            if (shares <= MINIMUM_LIQUIDITY) revert InsufficientLiquidity();
            shares -= MINIMUM_LIQUIDITY;
            _mint(address(0xdead), MINIMUM_LIQUIDITY);
        } else {
            uint256 usdtOptimal = maxKpkr * rU / rK;
            if (usdtOptimal <= maxUsdt) {
                kpkrUsed = maxKpkr;
                usdtUsed = usdtOptimal;
            } else {
                kpkrUsed = maxUsdt * rK / rU;
                usdtUsed = maxUsdt;
            }
            shares = FixedPointMathLib.min(kpkrUsed * supply / rK, usdtUsed * supply / rU);
        }

        if (shares == 0 || kpkrUsed == 0 || usdtUsed == 0) revert InsufficientLiquidity();
        if (shares < minShares) revert Slippage(shares, minShares);

        kpkr.safeTransferFrom(msg.sender, address(this), kpkrUsed);
        usdt.safeTransferFrom(msg.sender, address(this), usdtUsed);
        reserveKpkr = rK + kpkrUsed;
        reserveUsdt = rU + usdtUsed;
        _mint(to, shares);

        emit LiquidityAdded(to, kpkrUsed, usdtUsed, shares);
    }

    /// @notice Burn `shares` and receive the matching slice of both tokens.
    function removeLiquidity(uint256 shares, uint256 minKpkr, uint256 minUsdt, address to)
        external
        nonReentrant
        returns (uint256 kpkrOut, uint256 usdtOut)
    {
        if (to == address(0)) revert ZeroAddress();
        if (shares == 0) revert ZeroAmount();

        uint256 supply = totalSupply();
        kpkrOut = shares * reserveKpkr / supply;
        usdtOut = shares * reserveUsdt / supply;
        if (kpkrOut == 0 || usdtOut == 0) revert InsufficientLiquidity();
        if (kpkrOut < minKpkr) revert Slippage(kpkrOut, minKpkr);
        if (usdtOut < minUsdt) revert Slippage(usdtOut, minUsdt);

        _burn(msg.sender, shares);
        reserveKpkr -= kpkrOut;
        reserveUsdt -= usdtOut;
        kpkr.safeTransfer(to, kpkrOut);
        usdt.safeTransfer(to, usdtOut);

        emit LiquidityRemoved(msg.sender, kpkrOut, usdtOut, shares);
    }

    /*//////////////////////////////////////////////////////////////
                                  SWAP
    //////////////////////////////////////////////////////////////*/

    /// @notice Sell exactly `amountIn` of `tokenIn` (kPKR or USDT) for the other token.
    function swapExactIn(address tokenIn, uint256 amountIn, uint256 minOut, address to)
        external
        nonReentrant
        returns (uint256 amountOut)
    {
        if (to == address(0)) revert ZeroAddress();
        if (amountIn == 0) revert ZeroAmount();
        bool kpkrIn = tokenIn == kpkr;
        if (!kpkrIn && tokenIn != usdt) revert UnknownToken(tokenIn);

        (uint256 rIn, uint256 rOut) = kpkrIn ? (reserveKpkr, reserveUsdt) : (reserveUsdt, reserveKpkr);
        amountOut = quoteOut(amountIn, rIn, rOut);
        if (amountOut == 0) revert InsufficientLiquidity();
        if (amountOut < minOut) revert Slippage(amountOut, minOut);

        tokenIn.safeTransferFrom(msg.sender, address(this), amountIn);
        if (kpkrIn) {
            reserveKpkr = rIn + amountIn;
            reserveUsdt = rOut - amountOut;
            usdt.safeTransfer(to, amountOut);
        } else {
            reserveUsdt = rIn + amountIn;
            reserveKpkr = rOut - amountOut;
            kpkr.safeTransfer(to, amountOut);
        }

        emit Swap(msg.sender, tokenIn, amountIn, amountOut, to);
    }

    /// @notice Output for `amountIn` against reserves `rIn` / `rOut`, fee included.
    function quoteOut(uint256 amountIn, uint256 rIn, uint256 rOut) public pure returns (uint256) {
        if (rIn == 0 || rOut == 0) return 0;
        uint256 inWithFee = amountIn * (10_000 - FEE_BPS);
        return inWithFee * rOut / (rIn * 10_000 + inWithFee);
    }

    /// @notice Convenience quote for the current reserves.
    function quote(address tokenIn, uint256 amountIn) external view returns (uint256) {
        if (tokenIn == kpkr) return quoteOut(amountIn, reserveKpkr, reserveUsdt);
        if (tokenIn == usdt) return quoteOut(amountIn, reserveUsdt, reserveKpkr);
        revert UnknownToken(tokenIn);
    }

    function reserves() external view returns (uint256, uint256) {
        return (reserveKpkr, reserveUsdt);
    }
}
