# Kerb — Build Plan

Foundry 1.10, solady v0.1.27. Fuji chainId 43113.
Verified live: WAVAX `0xd00ae08403B9bbb9124bB305C09058E32C39A48c`,
Chainlink AVAX/USD `0x5498BB86BC934c8D34FDA08E81D444153d0D06aD` (AVAX≈$6.64).

## Shared contracts (authored up front by orchestrator)
- `src/interfaces/IKerb.sol` — IPkrOracle, IKerbMintable, IAdvanceHook, IPsxReserve, IWAVAX, IAggregatorV3.
- Roles: solady `OwnableRoles`. Role bits in interfaces: `MINTER`, `PAUSER`, `UPDATER`, `AP` (authorized participant).

## Parallel slices (TDD each: tests then impl, isolated files)
- **Slice A — Money core**: `kPKR.sol`, `PkrOracle.sol`, `PegModule.sol` + tests.
  Depends on: IKerb, MockUSDT.
- **Slice B — Trading**: `BatchFX.sol`, `KerbRouter.sol` + tests. Depends on: IKerb,
  kPKR address (interface only), MockUSDT, MockWAVAX, Chainlink interface.
- **Slice C — Advances + stocks**: `AdvancePool.sol` (ERC4626), `PsxTracker.sol` + tests.
  Depends on: IKerb, MockUSDT.
- **Slice D — On-chain site**: `KerbSite.sol` (SSTORE2 chunks, `html()`), the dapp HTML
  itself (taste-skill UI, ERC-8244 self-contained, window.ethereum), chunker script.
- **Mocks** (orchestrator): `MockUSDT.sol`, `MockWAVAX.sol`.

## Integration (orchestrator, after slices)
- `script/Deploy.s.sol` wires everything for Fuji.
- Fresh deployer key via `cast wallet new` → `.env` (gitignored); ask user to faucet-fund.
- `forge build` + `forge test` full suite green = done.

## Verification per slice
Each slice runs only its own test files (`forge test --match-path`). Full `forge test`
once at integration.
