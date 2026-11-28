// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {OwnableRoles} from "solady/auth/OwnableRoles.sol";
import {ReentrancyGuard} from "solady/utils/ReentrancyGuard.sol";
import {SafeTransferLib} from "solady/utils/SafeTransferLib.sol";
import {FixedPointMathLib} from "solady/utils/FixedPointMathLib.sol";
import {IERC20, IAdvanceHook} from "./interfaces/IKerb.sol";

/// @title BatchFX
/// @notice Generic uniform-price batch auction, one book per (tokenA, tokenB) market.
///         Orders are collected for a fixed epoch; anyone settles after the epoch ends;
///         every crossing order clears at ONE uniform price, which removes the ordering
///         advantage that lets searchers front-run a continuous AMM. A flat protocol fee
///         (`FEE_BPS`) is taken from each filled trader's output.
/// @dev Clearing algorithm (documented so it can be audited):
///      - A `SellA` order offers `amountIn` of tokenA and will accept any price
///        `p >= limitPrice`; a `BuyA` order offers `amountIn` of tokenB and will accept
///        any price `p <= limitPrice`. Price `p` is tokenB base units per 1e18 tokenA
///        base units (wad).
///      - For each candidate price (the set of submitted limit prices) we compute willing
///        supply of A and willing demand for A, and take the price maximising matched A
///        volume. Both sides are pro-rated to that matched volume.
///      - Settlement stores the clearing price and each side's fill ratio; traders then
///        `claim` their filled output (minus fee) plus any unfilled remainder. On the
///        output leg the optional {IAdvanceHook} is invoked with the token the trader
///        receives (tokenB for a seller, tokenA for a buyer) — this is how a freelancer's
///        kPKR proceeds auto-repay an AdvancePool draw.
contract BatchFX is OwnableRoles, ReentrancyGuard {
    using SafeTransferLib for address;
    using FixedPointMathLib for uint256;

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                        CONSTANTS                           */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Protocol fee on each filled trader's output, in basis points.
    uint256 public constant FEE_BPS = 10;
    uint256 internal constant BPS = 10_000;
    uint256 internal constant WAD = 1e18;

    /// @notice Maximum live orders per epoch, bounding settlement gas.
    uint256 public constant MAX_ORDERS = 48;

    /// @notice Protocol fees booked per token and still withdrawable by the owner.
    mapping(address token => uint256) public feesAccrued;

    /// @dev `skim` asked for more than the booked fees.
    error ExceedsAccruedFees();

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          TYPES                             */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    enum Side {
        BuyA, // pays tokenB, receives tokenA
        SellA // pays tokenA, receives tokenB
    }

    struct Order {
        address owner;
        Side side;
        uint256 amountIn;
        uint256 limitPrice; // wad, tokenB per 1e18 tokenA
        bool claimed;
    }

    struct Market {
        address tokenA;
        address tokenB;
        uint64 epochDuration;
        uint64 epochStart;
        uint256 epoch; // current (open) epoch id
    }

    struct Settlement {
        bool settled;
        uint256 clearingPrice; // wad
        uint256 sellFillWad; // fraction of each willing sell filled
        uint256 buyFillWad; // fraction of each willing buy's A-demand filled
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          STATE                             */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    Market[] internal _markets;

    /// @dev marketId => epoch => orders.
    mapping(uint256 => mapping(uint256 => Order[])) internal _orders;
    /// @dev marketId => epoch => settlement result.
    mapping(uint256 => mapping(uint256 => Settlement)) internal _settlements;

    /// @notice Optional advance-repayment hook fired on each trader's output leg.
    IAdvanceHook public hook;

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                      EVENTS & ERRORS                       */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    event MarketCreated(uint256 indexed marketId, address indexed tokenA, address indexed tokenB, uint64 epochDuration);
    event OrderSubmitted(
        uint256 indexed marketId, uint256 indexed epoch, uint256 indexed orderId, address owner, Side side, uint256 amountIn, uint256 limitPrice
    );
    event Settled(uint256 indexed marketId, uint256 indexed epoch, uint256 clearingPrice, uint256 matchedA);
    event Claimed(uint256 indexed marketId, uint256 indexed epoch, uint256 indexed orderId, uint256 output, uint256 refund);
    event HookSet(address indexed hook);

    error NoSuchMarket();
    error EpochNotEnded();
    error EpochEnded();
    error AlreadySettled();
    error NotSettled();
    error OrderBookFull();
    error ZeroAmount();
    error ZeroPrice();
    error NotOrderOwner();
    error AlreadyClaimed();
    error NothingToClaim();

    constructor(address owner_) {
        _initializeOwner(owner_);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                     MARKET ADMIN                           */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Create a market for `tokenA`/`tokenB` with a fixed epoch length.
    function createMarket(address tokenA, address tokenB, uint64 epochDuration) external onlyOwner returns (uint256 id) {
        if (tokenA == address(0) || tokenB == address(0) || epochDuration == 0) revert ZeroAmount();
        id = _markets.length;
        _markets.push(Market({tokenA: tokenA, tokenB: tokenB, epochDuration: epochDuration, epochStart: uint64(block.timestamp), epoch: 0}));
        emit MarketCreated(id, tokenA, tokenB, epochDuration);
    }

    /// @notice Set (or clear) the advance-repayment hook. Owner only.
    function setHook(IAdvanceHook newHook) external onlyOwner {
        hook = newHook;
        emit HookSet(address(newHook));
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                        ORDERS                              */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Submit a limit order into the current epoch. Pulls `amountIn` of the input
    ///         token (tokenA for a sell, tokenB for a buy).
    /// @param marketId Market to trade.
    /// @param side BuyA (pay tokenB) or SellA (pay tokenA).
    /// @param amountIn Amount of the input token to commit.
    /// @param limitPrice Worst acceptable price, wad (tokenB per 1e18 tokenA).
    function submitOrder(uint256 marketId, Side side, uint256 amountIn, uint256 limitPrice)
        external
        nonReentrant
        returns (uint256 orderId)
    {
        Market storage m = _market(marketId);
        _rollIfNeeded(m);
        if (block.timestamp >= m.epochStart + m.epochDuration) revert EpochEnded();
        if (amountIn == 0) revert ZeroAmount();
        if (limitPrice == 0) revert ZeroPrice();

        Order[] storage book = _orders[marketId][m.epoch];
        if (book.length >= MAX_ORDERS) revert OrderBookFull();

        address inToken = side == Side.SellA ? m.tokenA : m.tokenB;
        inToken.safeTransferFrom(msg.sender, address(this), amountIn);

        orderId = book.length;
        book.push(Order({owner: msg.sender, side: side, amountIn: amountIn, limitPrice: limitPrice, claimed: false}));
        emit OrderSubmitted(marketId, m.epoch, orderId, msg.sender, side, amountIn, limitPrice);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                       SETTLEMENT                           */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Settle the current epoch once it has ended. Computes the uniform clearing
    ///         price that maximises matched volume and opens the next epoch. Anyone may call.
    function settle(uint256 marketId) external nonReentrant {
        Market storage m = _market(marketId);
        if (block.timestamp < m.epochStart + m.epochDuration) revert EpochNotEnded();

        uint256 epoch = m.epoch;
        Settlement storage s = _settlements[marketId][epoch];
        if (s.settled) revert AlreadySettled();

        Order[] storage book = _orders[marketId][epoch];
        (uint256 clearingPrice, uint256 matchedA, uint256 willingSellA, uint256 willingBuyA) = _clear(book);

        s.settled = true;
        s.clearingPrice = clearingPrice;
        s.sellFillWad = willingSellA == 0 ? 0 : matchedA.fullMulDiv(WAD, willingSellA);
        s.buyFillWad = willingBuyA == 0 ? 0 : matchedA.fullMulDiv(WAD, willingBuyA);

        // Open the next epoch.
        m.epoch = epoch + 1;
        m.epochStart = uint64(block.timestamp);

        emit Settled(marketId, epoch, clearingPrice, matchedA);
    }

    /// @dev Pure clearing search over the candidate prices present in the book.
    function _clear(Order[] storage book)
        internal
        view
        returns (uint256 bestPrice, uint256 bestMatched, uint256 bestSellA, uint256 bestBuyA)
    {
        uint256 n = book.length;
        for (uint256 i; i < n; ++i) {
            uint256 p = book[i].limitPrice;
            uint256 sellA;
            uint256 buyA;
            for (uint256 j; j < n; ++j) {
                Order storage o = book[j];
                if (o.side == Side.SellA) {
                    if (o.limitPrice <= p) sellA += o.amountIn;
                } else {
                    // willing buyer: limit >= p; demand in A = amountIn(B) * WAD / p
                    if (o.limitPrice >= p) buyA += o.amountIn.fullMulDiv(WAD, p);
                }
            }
            uint256 matched = sellA < buyA ? sellA : buyA;
            if (matched > bestMatched) {
                bestMatched = matched;
                bestPrice = p;
                bestSellA = sellA;
                bestBuyA = buyA;
            }
        }
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                          CLAIM                             */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Claim an order's filled output (net of fee) plus any unfilled remainder,
    ///         after its epoch has settled. Callable by the order owner.
    /// @param marketId Market the order belongs to.
    /// @param epoch Settled epoch the order was placed in.
    /// @param orderId Order index within that epoch.
    function claim(uint256 marketId, uint256 epoch, uint256 orderId) external nonReentrant {
        Market storage m = _market(marketId);
        Settlement storage s = _settlements[marketId][epoch];
        if (!s.settled) revert NotSettled();

        Order storage o = _orders[marketId][epoch][orderId];
        if (o.owner != msg.sender) revert NotOrderOwner();
        if (o.claimed) revert AlreadyClaimed();
        o.claimed = true;

        uint256 p = s.clearingPrice;
        address outToken;
        uint256 grossOut; // output token amount before fee
        uint256 refund; // input token refunded
        address inToken;

        if (o.side == Side.SellA) {
            inToken = m.tokenA;
            outToken = m.tokenB;
            uint256 filledA;
            if (p != 0 && o.limitPrice <= p) {
                filledA = o.amountIn.fullMulDiv(s.sellFillWad, WAD);
            }
            grossOut = filledA.fullMulDiv(p, WAD); // tokenB owed
            refund = o.amountIn - filledA; // unsold tokenA
        } else {
            inToken = m.tokenB;
            outToken = m.tokenA;
            uint256 filledA;
            uint256 spentB;
            if (p != 0 && o.limitPrice >= p) {
                uint256 demandA = o.amountIn.fullMulDiv(WAD, p);
                filledA = demandA.fullMulDiv(s.buyFillWad, WAD);
                spentB = filledA.fullMulDiv(p, WAD);
            }
            grossOut = filledA; // tokenA owed
            refund = o.amountIn - spentB; // unspent tokenB
        }

        if (grossOut == 0 && refund == 0) revert NothingToClaim();

        uint256 fee = grossOut.fullMulDiv(FEE_BPS, BPS);
        uint256 netOut = grossOut - fee; // fee retained by the contract
        if (fee != 0) feesAccrued[outToken] += fee;

        if (netOut != 0) {
            uint256 taken = _fireHook(o.owner, outToken, netOut);
            uint256 toUser = netOut - taken;
            if (toUser != 0) outToken.safeTransfer(o.owner, toUser);
        }
        if (refund != 0) inToken.safeTransfer(o.owner, refund);

        emit Claimed(marketId, epoch, orderId, netOut, refund);
    }

    /// @dev Invoke the advance hook on the output leg. Isolated so a hook revert can never
    ///      brick a trader's claim; a failing hook simply takes nothing.
    function _fireHook(address user, address token, uint256 amount) internal returns (uint256 taken) {
        IAdvanceHook h = hook;
        if (address(h) == address(0)) return 0;
        // Approve the hook to pull up to `amount` of the output token for repayment.
        token.safeApprove(address(h), amount);
        try h.onSettle(user, token, amount) returns (uint256 t) {
            taken = t > amount ? amount : t;
        } catch {
            taken = 0;
        }
        token.safeApprove(address(h), 0);
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                      FEES & VIEWS                          */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:´*.´•*.•°.•°:°.´:•˚°.*°.˚:*.´+°.•*/

    /// @notice Withdraw accrued protocol fees in `token`. Owner only.
    /// @dev Capped at the fees booked in `claim`, so the owner can never reach tokens that
    ///      belong to unsettled or unclaimed orders.
    function skim(address token, address to, uint256 amount) external onlyOwner {
        if (amount > feesAccrued[token]) revert ExceedsAccruedFees();
        feesAccrued[token] -= amount;
        token.safeTransfer(to, amount);
    }

    function marketCount() external view returns (uint256) {
        return _markets.length;
    }

    function market(uint256 marketId) external view returns (Market memory) {
        return _market(marketId);
    }

    function currentEpoch(uint256 marketId) external view returns (uint256) {
        return _market(marketId).epoch;
    }

    /// @notice Seconds until the current epoch ends (0 once it has ended).
    function timeToSettle(uint256 marketId) external view returns (uint256) {
        Market storage m = _market(marketId);
        uint256 end = uint256(m.epochStart) + m.epochDuration;
        return block.timestamp >= end ? 0 : end - block.timestamp;
    }

    function orderCount(uint256 marketId, uint256 epoch) external view returns (uint256) {
        return _orders[marketId][epoch].length;
    }

    function getOrder(uint256 marketId, uint256 epoch, uint256 orderId) external view returns (Order memory) {
        return _orders[marketId][epoch][orderId];
    }

    function settlementOf(uint256 marketId, uint256 epoch) external view returns (Settlement memory) {
        return _settlements[marketId][epoch];
    }

    /*´:°•.°+.*•´.*:˚.°*.˚•´.°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´.*:*/
    /*                        INTERNAL                            */
    /*.•°:°.´+˚.*°.˚:*.´•*.+°.•°:°•.°•.*•´.*:˚.°*.˚•´.°:°•.°+.*•´*/

    function _market(uint256 marketId) internal view returns (Market storage m) {
        if (marketId >= _markets.length) revert NoSuchMarket();
        m = _markets[marketId];
    }

    /// @dev No implicit roll: epochs advance only on explicit settle, so an unsettled ended
    ///      epoch is never skipped. This is a no-op kept for call-site clarity.
    function _rollIfNeeded(Market storage) internal pure {}
}
