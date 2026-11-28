// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @dev Shared role bits for Kerb contracts (solady OwnableRoles).
library KerbRoles {
    uint256 internal constant MINTER = 1 << 0;
    uint256 internal constant PAUSER = 1 << 1;
    uint256 internal constant UPDATER = 1 << 2; // oracle updater
    uint256 internal constant AP = 1 << 3; // authorized participant (KYC gate)
}

/// @dev Minimal ERC20 surface used across Kerb.
interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
    function allowance(address, address) external view returns (uint256);
    function decimals() external view returns (uint8);
}

/// @dev kPKR mint/burn capability, gated by reserve attestation.
interface IKerbMintable is IERC20 {
    /// @notice Max total supply currently permitted by attested reserves (6 dec).
    function reserveCap() external view returns (uint256);
    /// @notice Mint up to reserveCap. Reverts past the cap. MINTER only.
    function mint(address to, uint256 amount) external;
    /// @notice Burn from an account (MINTER, used by peg/redeem modules).
    function burn(address from, uint256 amount) external;
}

/// @dev USD/PKR push oracle, 8 decimals (PKR per 1 USD).
interface IPkrOracle {
    /// @notice USD/PKR price (8 dec) and the timestamp it was set.
    function latest() external view returns (uint256 price, uint256 updatedAt);
    /// @notice Reverts if the price is stale beyond maxStalePeriod.
    function price() external view returns (uint256);
}

/// @dev Chainlink-style aggregator (AVAX/USD on Fuji).
interface IAggregatorV3 {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

/// @dev WAVAX wrap/unwrap (Fuji 0xd00ae08403B9bbb9124bB305C09058E32C39A48c).
interface IWAVAX is IERC20 {
    function deposit() external payable;
    function withdraw(uint256) external;
}

/// @dev Per-order settlement hook invoked by BatchFX when a user receives output.
///      Used by AdvancePool to auto-repay a freelancer's advance on conversion.
interface IAdvanceHook {
    /// @notice Called by BatchFX after settling `user`'s fill in `token`.
    /// @return taken Amount of `token` pulled by the hook for repayment.
    function onSettle(address user, address token, uint256 amount) external returns (uint256 taken);
}

/// @dev Proof-of-reserve style attestation for a tracker token.
interface IPsxReserve {
    /// @notice Attested units of the underlying stock held in custody (share dec).
    function attestedReserve() external view returns (uint256);
}
