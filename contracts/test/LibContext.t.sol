// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {LibContext} from "../src/libraries/LibContext.sol";

contract LibContextTest is Test {
    string constant SIGNER = "0x51050ec063d393217B436747617aD1C2285Aeeee";

    function parse(string memory context) public pure returns (bytes memory signer, string[] memory urls) {
        return LibContext.parse(bytes(context));
    }

    function _expectInvalid(string memory context) internal {
        vm.expectRevert(abi.encodeWithSelector(LibContext.InvalidContext.selector, context));
        this.parse(context);
    }

    function test_address() external pure {
        (bytes memory signer, string[] memory urls) = parse(string.concat(SIGNER, " http://a"));
        assertEq(signer, abi.encodePacked(0x51050ec063d393217B436747617aD1C2285Aeeee));
        assertEq(urls.length, 1);
        assertEq(urls[0], "http://a");
    }

    function test_extraSpaces() external pure {
        (, string[] memory urls) = parse(string.concat("  ", SIGNER, "  a   b "));
        assertEq(urls.length, 2);
        assertEq(urls[0], "a");
        assertEq(urls[1], "b");
    }

    function test_roundtrip(bytes memory signer, uint8 n) external pure {
        vm.assume(signer.length >= 20);
        string memory context = vm.toString(signer);
        n = 1 + n % 8;
        for (uint256 i; i < n; ++i) {
            context = string.concat(context, " https://", vm.toString(i));
        }
        (bytes memory parsed, string[] memory urls) = parse(context);
        assertEq(parsed, signer);
        assertEq(urls.length, n);
        for (uint256 i; i < n; ++i) {
            assertEq(urls[i], string.concat("https://", vm.toString(i)));
        }
    }

    /// @dev Every byte, anywhere in the signer: `[0-9a-fA-F]` is accepted, and nothing else.
    function test_hex(uint256 pos) external {
        pos = 2 + pos % 40;
        for (uint256 c; c < 256; ++c) {
            bytes memory context = bytes(string.concat(SIGNER, " a"));
            context[pos] = bytes1(uint8(c));
            uint256 nibble = _indexOf("0123456789abcdef", c);
            if (nibble == 16) nibble = _indexOf("0123456789ABCDEF", c);
            if (nibble == 16) {
                _expectInvalid(string(context));
            } else {
                uint256 shift = 4 * (41 - pos);
                uint160 expected = uint160(0x51050ec063d393217B436747617aD1C2285Aeeee);
                expected = uint160((expected & ~(uint256(15) << shift)) | (nibble << shift));
                (bytes memory signer,) = this.parse(string(context));
                assertEq(signer, abi.encodePacked(expected));
            }
        }
    }

    function _indexOf(bytes memory v, uint256 c) internal pure returns (uint256 i) {
        while (i < v.length && uint8(v[i]) != c) ++i;
    }

    function test_invalid() external {
        _expectInvalid("");
        _expectInvalid("   ");
        _expectInvalid("http://a");
        _expectInvalid(SIGNER); // no url
        _expectInvalid(string.concat(SIGNER, " "));
        _expectInvalid(string.concat("http://a ", SIGNER)); // wrong order
        _expectInvalid("0x51050ec063d393217B436747617aD1C2285Aee http://a"); // 19 bytes
        _expectInvalid("0x51050ec063d393217B436747617aD1C2285Aeeeef http://a"); // half a byte
        _expectInvalid("0x51050ec063d393217B436747617aD1C2285Aeeeg http://a"); // not hex
        _expectInvalid("51050ec063d393217B436747617aD1C2285Aeeeeaa http://a"); // no prefix
    }
}
