// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";

import {IWAVAX} from "./interfaces/IKerb.sol";
import {KerbPair} from "./KerbPair.sol";

/// @title KerbAvaxRouter: use the AVAX/kPKR pool with plain AVAX
/// @notice The pool trades WAVAX. This router wraps and unwraps for the caller so a user can
///         swap native AVAX for PKR (and back), add liquidity with AVAX and withdraw it as AVAX,
///         each in a single transaction.
/// @dev Bound to one pool at construction, so a caller can never point it at a hostile contract.
///      It holds nothing between calls: every leftover (unused AVAX or kPKR) goes back to the caller.
contract KerbAvaxRouter is ReentrancyGuard {
    using SafeTransferLib for address;

    error ZeroAmount();
    error ZeroAddress();
    error OnlyWavax();

    IWAVAX public immutable wavax;
    address public immutable kpkr;
    KerbPair public immutable pool;

    constructor(KerbPair pool_) {
        pool = pool_;
        wavax = IWAVAX(pool_.asset());
        kpkr = pool_.kpkr();
    }

    /// @notice AVAX in, kPKR out.
    function swapAvaxForKpkr(uint256 minOut, address to) external payable nonReentrant returns (uint256 out) {
        if (msg.value == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();
        wavax.deposit{value: msg.value}();
        address(wavax).safeApprove(address(pool), msg.value);
        out = pool.swapExactIn(address(wavax), msg.value, minOut, to);
    }

    /// @notice kPKR in (approve this router first), AVAX out.
    function swapKpkrForAvax(uint256 amountIn, uint256 minOut, address to) external nonReentrant returns (uint256 out) {
        if (amountIn == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();
        kpkr.safeTransferFrom(msg.sender, address(this), amountIn);
        kpkr.safeApprove(address(pool), amountIn);
        out = pool.swapExactIn(kpkr, amountIn, minOut, address(this));
        wavax.withdraw(out);
        to.safeTransferETH(out);
    }

    /// @notice Add liquidity with AVAX (sent with the call) and up to `maxKpkr` kPKR (approve first).
    ///         Whatever does not match the pool's ratio is returned to the caller.
    function addLiquidityAvax(uint256 maxKpkr, uint256 minShares, address to)
        external
        payable
        nonReentrant
        returns (uint256 avaxUsed, uint256 kpkrUsed, uint256 shares)
    {
        if (msg.value == 0 || maxKpkr == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();

        wavax.deposit{value: msg.value}();
        kpkr.safeTransferFrom(msg.sender, address(this), maxKpkr);
        address(wavax).safeApprove(address(pool), msg.value);
        kpkr.safeApprove(address(pool), maxKpkr);

        (avaxUsed, kpkrUsed, shares) = pool.addLiquidity(msg.value, maxKpkr, minShares, to);

        address(wavax).safeApprove(address(pool), 0);
        kpkr.safeApprove(address(pool), 0);

        uint256 avaxBack = msg.value - avaxUsed;
        if (avaxBack != 0) {
            wavax.withdraw(avaxBack);
            msg.sender.safeTransferETH(avaxBack);
        }
        uint256 kpkrBack = maxKpkr - kpkrUsed;
        if (kpkrBack != 0) kpkr.safeTransfer(msg.sender, kpkrBack);
    }

    /// @notice Burn `shares` (approve the pool's share token to this router first) and get AVAX and kPKR.
    function removeLiquidityAvax(uint256 shares, uint256 minAvax, uint256 minKpkr, address to)
        external
        nonReentrant
        returns (uint256 avaxOut, uint256 kpkrOut)
    {
        if (shares == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddress();

        address(pool).safeTransferFrom(msg.sender, address(this), shares);
        (avaxOut, kpkrOut) = pool.removeLiquidity(shares, minAvax, minKpkr, address(this));
        wavax.withdraw(avaxOut);
        to.safeTransferETH(avaxOut);
        kpkr.safeTransfer(to, kpkrOut);
    }

    receive() external payable {
        if (msg.sender != address(wavax)) revert OnlyWavax();
    }
}
