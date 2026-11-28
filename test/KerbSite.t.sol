// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {KerbSite} from "../src/KerbSite.sol";

/// @dev Acceptance suite for the ERC-8244 document host. The frontend test doubles as
///      the chunking recipe for the deploy script: read frontend/kerb.html, cut it into
///      <= 24,000 byte pieces, store one SSTORE2 chunk per piece, then serve it back.
contract KerbSiteTest is Test {
    event ChunkAdded(uint256 indexed index, address pointer);
    event ChunkUpdated(uint256 indexed index, address oldPointer, address newPointer);
    event ChunksCleared(uint256 count);

    uint256 internal constant CHUNK_SIZE = 24_000;
    address internal constant STRANGER = address(0xB0B);

    KerbSite internal site;

    function setUp() public {
        site = new KerbSite();
    }

    function testEmptySiteReturnsEmptyHtml() public view {
        assertEq(site.chunkCount(), 0);
        assertEq(bytes(site.html()).length, 0);
    }

    function testServesFrontendByteForByte() public {
        string memory document = vm.readFile("frontend/kerb.html");
        bytes memory raw = bytes(document);
        assertGt(raw.length, 8_000, "frontend/kerb.html missing or implausibly small");

        uint256 count = (raw.length + CHUNK_SIZE - 1) / CHUNK_SIZE;
        for (uint256 i; i < count; ++i) {
            uint256 start = i * CHUNK_SIZE;
            uint256 length = raw.length - start;
            if (length > CHUNK_SIZE) length = CHUNK_SIZE;
            site.addChunk(_slice(raw, start, length));
        }

        assertEq(site.chunkCount(), count);

        bytes memory served = bytes(site.html());
        assertEq(served.length, raw.length, "served length differs from file");
        assertEq(keccak256(served), keccak256(raw), "served bytes differ from file");
        assertEq(string(served), document);

        emit log_named_uint("kerb.html bytes", raw.length);
        emit log_named_uint("chunks at 24000 bytes", count);
    }

    function testFrontendIsSelfContained() public {
        string memory document = vm.readFile("frontend/kerb.html");
        assertFalse(_contains(document, "<script src"), "external script tag");
        assertFalse(_contains(document, "<link rel=\"stylesheet\""), "external stylesheet");
        assertFalse(_contains(document, "@import"), "css import");
        assertFalse(_contains(document, "src=\"http"), "remote resource url");
        assertFalse(_contains(document, "url(http"), "remote css url");
    }

    function testChunksConcatenateInOrder() public {
        site.addChunk(bytes("alpha"));
        site.addChunk(bytes("beta"));
        site.addChunk(bytes("gamma"));
        assertEq(site.chunkCount(), 3);
        assertEq(site.html(), string("alphabetagamma"));
    }

    function testAddChunkEmitsIndexAndPointer() public {
        vm.expectEmit(true, false, false, false, address(site));
        emit ChunkAdded(0, address(0));
        site.addChunk(bytes("hello"));
        site.addChunk(bytes(" world"));

        assertTrue(site.chunkAt(0) != address(0));
        assertTrue(site.chunkAt(1) != address(0));
        assertTrue(site.chunkAt(0) != site.chunkAt(1));
        assertEq(site.html(), string("hello world"));
    }

    function testSetChunkReplacesInPlace() public {
        site.addChunk(bytes("alpha"));
        site.addChunk(bytes("beta"));
        site.addChunk(bytes("gamma"));

        address oldPointer = site.chunkAt(1);
        vm.expectEmit(true, false, false, false, address(site));
        emit ChunkUpdated(1, address(0), address(0));
        site.setChunk(1, bytes("BETA-and-longer"));

        assertEq(site.chunkCount(), 3);
        assertTrue(site.chunkAt(1) != oldPointer);
        assertEq(site.html(), string("alphaBETA-and-longergamma"));
    }

    function testSetChunkOutOfRangeReverts() public {
        site.addChunk(bytes("only"));

        vm.expectRevert(abi.encodeWithSelector(KerbSite.ChunkIndexOutOfRange.selector, 1, 1));
        site.setChunk(1, bytes("x"));

        vm.expectRevert(abi.encodeWithSelector(KerbSite.ChunkIndexOutOfRange.selector, type(uint256).max, 1));
        site.setChunk(type(uint256).max, bytes("x"));

        vm.expectRevert(abi.encodeWithSelector(KerbSite.ChunkIndexOutOfRange.selector, 1, 1));
        site.chunkAt(1);
    }

    function testClearChunksEmptiesDocumentAndIsIdempotent() public {
        site.addChunk(bytes("a"));
        site.addChunk(bytes("b"));

        vm.expectEmit(false, false, false, true, address(site));
        emit ChunksCleared(2);
        site.clearChunks();

        assertEq(site.chunkCount(), 0);
        assertEq(bytes(site.html()).length, 0);

        site.clearChunks();
        assertEq(site.chunkCount(), 0);
        assertEq(bytes(site.html()).length, 0);
    }

    function testOnlyOwnerCanMutate() public {
        vm.startPrank(STRANGER);

        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        site.addChunk(bytes("x"));

        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        site.setChunk(0, bytes("x"));

        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        site.clearChunks();

        vm.stopPrank();
    }

    function testOwnershipTransfersControl() public {
        site.transferOwnership(STRANGER);
        assertEq(site.owner(), STRANGER);

        vm.expectRevert(abi.encodeWithSignature("Unauthorized()"));
        site.addChunk(bytes("owner only"));

        vm.prank(STRANGER);
        site.addChunk(bytes("new owner"));
        assertEq(site.html(), string("new owner"));
    }

    function testRejectsEmptyAndOversizedChunks() public {
        vm.expectRevert(KerbSite.EmptyChunk.selector);
        site.addChunk("");

        bytes memory tooLarge = new bytes(24_576);
        vm.expectRevert(abi.encodeWithSelector(KerbSite.ChunkTooLarge.selector, 24_576));
        site.addChunk(tooLarge);

        site.addChunk(bytes("seed"));
        vm.expectRevert(abi.encodeWithSelector(KerbSite.ChunkTooLarge.selector, 30_000));
        site.setChunk(0, new bytes(30_000));
    }

    function testAcceptsLargestChunk() public {
        bytes memory largest = new bytes(site.MAX_CHUNK_SIZE());
        largest[0] = 0x3C; // '<'
        largest[largest.length - 1] = 0x3E; // '>'

        site.addChunk(largest);
        assertEq(site.chunkCount(), 1);
        bytes memory served = bytes(site.html());
        assertEq(served.length, largest.length);
        assertEq(keccak256(served), keccak256(largest));
    }

    function testHtmlAfterClearingAndRebuilding() public {
        site.addChunk(bytes("first"));
        site.clearChunks();
        site.addChunk(bytes("second"));
        site.addChunk(bytes("third"));
        assertEq(site.html(), string("secondthird"));
    }

    /// @dev Copies `length` bytes of `data` starting at `start` into a fresh byte string.
    function _slice(bytes memory data, uint256 start, uint256 length) internal pure returns (bytes memory out) {
        out = new bytes(length);
        for (uint256 i; i < length; ++i) {
            out[i] = data[start + i];
        }
    }

    /// @dev Plain substring probe for the self-containment guards.
    function _contains(string memory haystack, string memory needle) internal pure returns (bool) {
        bytes memory hay = bytes(haystack);
        bytes memory pin = bytes(needle);
        if (pin.length == 0 || hay.length < pin.length) return false;
        for (uint256 i; i <= hay.length - pin.length; ++i) {
            bool matched = true;
            for (uint256 j; j < pin.length; ++j) {
                if (hay[i + j] != pin[j]) {
                    matched = false;
                    break;
                }
            }
            if (matched) return true;
        }
        return false;
    }
}
