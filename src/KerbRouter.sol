// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {IWAVAX, IERC20} from "./interfaces/IKerb.sol";
import {BatchFX} from "./BatchFX.sol";

/// @title KerbRouter
/// @notice Lets users trade native AVAX through BatchFX's WAVAX market in one transaction,
///         in either direction: `swapAvaxIn` wraps AVAX and sells WAVAX, `swapAvaxOut`
///         pulls the market's tokenB (e.g. kPKR) and buys WAVAX. Claims are later forwarded
///         to the user, unwrapping any WAVAX leg to native AVAX.
/// @dev BatchFX pulls the input token from `msg.sender`, so the router must be the order
///      owner. It records which user owns each router-submitted order (and its side) and
///      exposes `claimFor` so anyone can settle a user's claim to the user's address.
contract KerbRouter is ReentrancyGuard {
    using SafeTransferLib for address;

    IWAVAX public immutable wavax;
    BatchFX public immutable batch;

    struct Ticket {
        address user;
        uint256 marketId;
        uint256 epoch;
        uint256 orderId;
        bool buy; // BuyA (tokenB -> tokenA) when true, SellA (tokenA -> tokenB) when false
        bool claimed;
    }

    Ticket[] internal _tickets;

    event AvaxOrderSubmitted(
        uint256 indexed ticketId, address indexed user, uint256 indexed marketId, uint256 epoch, uint256 orderId, bool buy
    );
    event ClaimedFor(uint256 indexed ticketId, address indexed user, uint256 outAvax, uint256 outToken, uint256 refund);

    error ZeroValue();
    error AlreadyClaimed();
    error UnknownTicket();

    constructor(IWAVAX wavax_, BatchFX batch_) {
        wavax = wavax_;
        batch = batch_;
    }

    /// @notice Wrap `msg.value` AVAX and submit a SellA order (WAVAX in) into `marketId`.
    /// @dev The WAVAX market must have tokenA = WAVAX. The resulting claim is owned by the
    ///      router and recorded against `msg.sender`.
    /// @param marketId BatchFX market whose tokenA is WAVAX.
    /// @param limitPrice Worst acceptable price (wad), as in BatchFX.
    function swapAvaxIn(uint256 marketId, uint256 limitPrice) external payable nonReentrant returns (uint256 ticketId) {
        if (msg.value == 0) revert ZeroValue();
        wavax.deposit{value: msg.value}();
        address(wavax).safeApprove(address(batch), msg.value);
        uint256 epoch = batch.currentEpoch(marketId);
        uint256 orderId = batch.submitOrder(marketId, BatchFX.Side.SellA, msg.value, limitPrice);

        ticketId = _record(msg.sender, marketId, epoch, orderId, false);
    }

    /// @notice Pull `amountIn` of the market's tokenB (e.g. kPKR) from `msg.sender` and
    ///         submit a BuyA order, so the user ends up buying WAVAX and receiving native
    ///         AVAX on claim. The caller must approve the router for tokenB first.
    /// @param marketId BatchFX market whose tokenA is WAVAX and tokenB is the input token.
    /// @param amountIn Amount of tokenB to commit.
    /// @param limitPrice Worst acceptable price (wad), as in BatchFX.
    function swapAvaxOut(uint256 marketId, uint256 amountIn, uint256 limitPrice)
        external
        nonReentrant
        returns (uint256 ticketId)
    {
        if (amountIn == 0) revert ZeroValue();
        address tokenB = batch.market(marketId).tokenB;
        tokenB.safeTransferFrom(msg.sender, address(this), amountIn);
        tokenB.safeApprove(address(batch), amountIn);
        uint256 epoch = batch.currentEpoch(marketId);
        uint256 orderId = batch.submitOrder(marketId, BatchFX.Side.BuyA, amountIn, limitPrice);

        ticketId = _record(msg.sender, marketId, epoch, orderId, true);
    }

    /// @dev Record a router-owned BatchFX order against its user and side.
    function _record(address user, uint256 marketId, uint256 epoch, uint256 orderId, bool buy)
        internal
        returns (uint256 ticketId)
    {
        ticketId = _tickets.length;
        _tickets.push(Ticket({user: user, marketId: marketId, epoch: epoch, orderId: orderId, buy: buy, claimed: false}));
        emit AvaxOrderSubmitted(ticketId, user, marketId, epoch, orderId, buy);
    }

    /// @notice Settle a recorded ticket: claim the router's BatchFX output and forward it to
    ///         the ticket's user. The output leg is tokenA for a BuyA ticket and tokenB for a
    ///         SellA ticket; the unfilled remainder comes back in the other token. Any WAVAX
    ///         received on either leg is unwrapped to native AVAX, anything else is forwarded
    ///         as an ERC20.
    /// @dev Permissionless: funds always go to the recorded user, so a third party can
    ///      settle on their behalf. BatchFX's own epoch must be settled first.
    function claimFor(uint256 ticketId) external nonReentrant {
        if (ticketId >= _tickets.length) revert UnknownTicket();
        Ticket storage t = _tickets[ticketId];
        if (t.claimed) revert AlreadyClaimed();
        t.claimed = true;

        BatchFX.Market memory m = batch.market(t.marketId);
        address outAddr = t.buy ? m.tokenA : m.tokenB;
        address refundAddr = t.buy ? m.tokenB : m.tokenA;
        address wavaxAddr = address(wavax);
        address user = t.user;

        uint256 outBefore = IERC20(outAddr).balanceOf(address(this));
        uint256 refundBefore = IERC20(refundAddr).balanceOf(address(this));

        batch.claim(t.marketId, t.epoch, t.orderId);

        uint256 outGot = IERC20(outAddr).balanceOf(address(this)) - outBefore;
        uint256 refund = IERC20(refundAddr).balanceOf(address(this)) - refundBefore;

        uint256 outAvax; // native AVAX paid as order output (excludes refunds)
        uint256 outToken; // non-WAVAX output token paid
        uint256 unwrap; // total WAVAX to unwrap and send: output and/or refund

        // Output leg: WAVAX is unwrapped below, any other token goes straight to the user.
        if (outAddr == wavaxAddr) {
            outAvax = outGot;
            unwrap = outGot;
        } else if (outGot != 0) {
            outAddr.safeTransfer(user, outGot);
            outToken = outGot;
        }

        // Refund leg (unfilled input token): reported only via `refund`.
        if (refundAddr == wavaxAddr) {
            unwrap += refund;
        } else if (refund != 0) {
            refundAddr.safeTransfer(user, refund);
        }

        if (unwrap != 0) {
            wavax.withdraw(unwrap);
            user.safeTransferETH(unwrap);
        }

        emit ClaimedFor(ticketId, user, outAvax, outToken, refund);
    }

    function ticketCount() external view returns (uint256) {
        return _tickets.length;
    }

    function ticket(uint256 ticketId) external view returns (Ticket memory) {
        return _tickets[ticketId];
    }

    receive() external payable {}
}
