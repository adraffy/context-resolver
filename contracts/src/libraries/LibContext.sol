// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

/// @dev Parser for the context: who signs, and where to ask.
///
///      Format: `<signer> <url> [<url>...]`
///
///      * `signer` is a 0x-prefixed ERC-7913 signer of 20+ bytes: an address, or `verifier || key`.
///      * `url` is an EIP-3668 gateway URL. If there are many, clients try them in order.
///      * Separated by one or more spaces.
///
///      eg. `0x51050ec063d393217B436747617aD1C2285Aeeee https://gateway.example`
///
library LibContext {
    /// @dev The text record with the context.
    string internal constant KEY = "ccip-context";

    /// @dev Resolver feature: `resolve(name, text(node, "ccip-context"))` is the context in use for `name`,
    ///      or empty if there is none. It never comes from a gateway.
    ///      Feature: `0xfffa5fed`
    bytes4 internal constant FEATURE = bytes4(keccak256("eth.ens.resolver.ccip-context"));

    /// @notice The context is not `<signer> <url> [<url>...]`.
    /// @dev Error selector: `0x206fb1e7`
    error InvalidContext(bytes context);

    /// @dev Parse the context.
    ///      Reverts `InvalidContext`.
    /// @param context The context.
    /// @return signer The ERC-7913 signer.
    /// @return urls The gateway URLs, 1 or more.
    function parse(bytes memory context) internal pure returns (bytes memory signer, string[] memory urls) {
        (uint256 start, uint256 end) = _next(context, 0);
        // "0x" + 20 bytes or more, in whole bytes
        if (end - start < 42 || (end - start) & 1 != 0 || context[start] != "0" || context[start + 1] != "x") {
            revert InvalidContext(context);
        }
        signer = new bytes((end - start) / 2 - 1);
        for (uint256 i; i < signer.length; ++i) {
            start += 2; // the first one skips "0x"
            uint256 b = (_fromHex(context[start]) << 4) | _fromHex(context[start + 1]);
            if (b > 255) revert InvalidContext(context);
            signer[i] = bytes1(uint8(b));
        }

        uint256 count;
        for (uint256 pos = end;; ++count) {
            (start, pos) = _next(context, pos);
            if (start == pos) break;
        }
        if (count == 0) revert InvalidContext(context);

        urls = new string[](count);
        for (uint256 i; i < count; ++i) {
            (start, end) = _next(context, end);
            urls[i] = string(_slice(context, start, end));
        }
    }

    /// @dev Determine if `key` is the text record with the context.
    function isKey(string memory key) internal pure returns (bool) {
        return keccak256(bytes(key)) == keccak256(bytes(KEY));
    }

    /// @dev Find the next word at or after `pos`. Empty (`start == end`) if there are no more.
    function _next(bytes memory v, uint256 pos) private pure returns (uint256 start, uint256 end) {
        start = pos;
        while (start < v.length && v[start] == " ") ++start;
        end = start;
        while (end < v.length && v[end] != " ") ++end;
    }

    /// @dev Convert a hex character of either case to its value, or 256 if it isn't one.
    function _fromHex(bytes1 c) private pure returns (uint256) {
        if (c >= "0" && c <= "9") return uint8(c) - 48;
        c |= 0x20; // to lowercase
        if (c >= "a" && c <= "f") return uint8(c) - 87;
        return 256;
    }

    /// @dev Copy `v[start:end]`. Assumes `start <= end <= v.length`.
    function _slice(bytes memory v, uint256 start, uint256 end) private pure returns (bytes memory ret) {
        ret = new bytes(end - start);
        assembly ("memory-safe") {
            mcopy(add(ret, 32), add(add(v, 32), start), sub(end, start))
        }
    }
}
