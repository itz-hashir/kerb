// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {OwnableRoles} from "solady/auth/OwnableRoles.sol";
import {SSTORE2} from "solady/utils/SSTORE2.sol";

/// @title KerbSite
/// @notice On-chain host for the Kerb dapp, served as one HTML document per ERC-8244.
/// @dev The document is written in pieces. Each piece is deployed as its own SSTORE2
///      data contract and only the resulting pointer is kept in storage; `html()`
///      reads every pointer back and concatenates the pieces in insertion order.
///
///      Chunk sizing: a data contract has to fit under the 24,576 byte code-size cap,
///      and SSTORE2 prefixes one STOP byte, so a single chunk is at most 24,575 bytes.
///      Callers split the document accordingly. On Fuji the 15M block gas limit makes
///      chunks of roughly 8,000-12,000 bytes the practical choice for a deploy script;
///      the contract itself accepts anything up to `MAX_CHUNK_SIZE` and leaves sizing
///      to the caller.
///
///      A chunk is immutable once written: `setChunk` deploys a replacement and leaves
///      the old code orphaned, which is why chunk updates cost a deployment.
contract KerbSite is OwnableRoles {
    /// @notice Largest byte string one SSTORE2 chunk can hold (24,576 byte code cap minus STOP).
    uint256 public constant MAX_CHUNK_SIZE = 24_575;

    /// @dev SSTORE2 data pointers, concatenated in this order by `html()`.
    address[] private _chunks;

    /// @notice Emitted when a chunk is appended at `index`.
    event ChunkAdded(uint256 indexed index, address pointer);

    /// @notice Emitted when chunk `index` is replaced; `oldPointer` keeps its bytecode forever.
    event ChunkUpdated(uint256 indexed index, address oldPointer, address newPointer);

    /// @notice Emitted when every chunk pointer is dropped; `count` chunks were removed.
    event ChunksCleared(uint256 count);

    /// @notice `index` is not a live chunk index, given the current `count`.
    error ChunkIndexOutOfRange(uint256 index, uint256 count);

    /// @notice Chunks must carry at least one byte so `chunkCount` and `html()` stay in step.
    error EmptyChunk();

    /// @notice Chunk exceeds `MAX_CHUNK_SIZE` and would not fit in one data contract.
    error ChunkTooLarge(uint256 size);

    constructor() {
        _initializeOwner(msg.sender);
    }

    /// @notice Appends `data` as the last chunk of the document. Owner only.
    /// @dev `data.length` must be in `[1, MAX_CHUNK_SIZE]`. Emits {ChunkAdded}.
    function addChunk(bytes calldata data) external onlyOwner {
        _validateChunk(data);
        address pointer = SSTORE2.write(data);
        uint256 index = _chunks.length;
        _chunks.push(pointer);
        emit ChunkAdded(index, pointer);
    }

    /// @notice Replaces chunk `index` with `data`. Owner only.
    /// @dev Emits {ChunkUpdated} with the pointer that was live before the call.
    ///      Reverts with {ChunkIndexOutOfRange} when `index >= chunkCount()`.
    function setChunk(uint256 index, bytes calldata data) external onlyOwner {
        uint256 count = _chunks.length;
        if (index >= count) revert ChunkIndexOutOfRange(index, count);
        _validateChunk(data);

        address oldPointer = _chunks[index];
        address newPointer = SSTORE2.write(data);
        _chunks[index] = newPointer;
        emit ChunkUpdated(index, oldPointer, newPointer);
    }

    /// @notice Drops every chunk pointer, leaving an empty document. Owner only.
    /// @dev The deployed data contracts are not (and cannot be) destroyed.
    function clearChunks() external onlyOwner {
        uint256 count = _chunks.length;
        delete _chunks;
        emit ChunksCleared(count);
    }

    /// @notice Number of chunks currently backing the document.
    function chunkCount() external view returns (uint256) {
        return _chunks.length;
    }

    /// @notice SSTORE2 data pointer for chunk `index`.
    /// @dev Reverts with {ChunkIndexOutOfRange} when `index >= chunkCount()`.
    function chunkAt(uint256 index) external view returns (address) {
        uint256 count = _chunks.length;
        if (index >= count) revert ChunkIndexOutOfRange(index, count);
        return _chunks[index];
    }

    /// @notice The complete Kerb dapp document, assembled from every stored chunk.
    /// @dev ERC-8244 entry point. Returns an empty string when no chunks are stored.
    ///      Chunks are concatenated in the order they were added.
    function html() external view returns (string memory) {
        uint256 count = _chunks.length;
        if (count == 0) return "";

        // SSTORE2 code is one STOP byte followed by the data.
        uint256 total;
        for (uint256 i; i < count; ++i) {
            total += _chunks[i].code.length - 1;
        }

        bytes memory document = new bytes(total);
        uint256 cursor;
        for (uint256 i; i < count; ++i) {
            bytes memory part = SSTORE2.read(_chunks[i]);
            uint256 length = part.length;

            // Copy word by word, then finish the tail byte by byte so the final write
            // never runs past the freshly allocated buffer.
            assembly ("memory-safe") {
                let dst := add(add(document, 0x20), cursor)
                let src := add(part, 0x20)
                let remaining := length
                for {} iszero(lt(remaining, 0x20)) {} {
                    mstore(dst, mload(src))
                    dst := add(dst, 0x20)
                    src := add(src, 0x20)
                    remaining := sub(remaining, 0x20)
                }
                for {} remaining {} {
                    mstore8(dst, byte(0, mload(src)))
                    dst := add(dst, 1)
                    src := add(src, 1)
                    remaining := sub(remaining, 1)
                }
            }

            cursor += length;
        }

        return string(document);
    }

    /// @dev Shared chunk validation for {addChunk} and {setChunk}.
    function _validateChunk(bytes calldata data) private pure {
        uint256 size = data.length;
        if (size == 0) revert EmptyChunk();
        if (size > MAX_CHUNK_SIZE) revert ChunkTooLarge(size);
    }
}
