// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

import {HexUtils} from "../vendor/ens-contracts/HexUtils.sol";

/// @dev Parser for the context: who signs, and where to ask.
///
///      Format: `<signer> <url> [<url>...]`
///
///      * `signer` is a 0x-prefixed ERC-7913 signer of 20+ bytes: an address, or `verifier || key`.
///      * `url` is an EIP-3668 gateway URL. If there are many, clients try them in order.
///      * Separated by one or more spaces.
///
///      eg. `0x51050ec063d393217B436747617aD1C2285Aeeee https://gateway.example/?origin=0x...`
///
library LibContext {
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
        bool valid;
        (signer, valid) = HexUtils.hexToBytes(context, start + 2, end);
        if (!valid) revert InvalidContext(context);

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

    /// @dev Find the next word at or after `pos`. Empty (`start == end`) if there are no more.
    function _next(bytes memory v, uint256 pos) private pure returns (uint256 start, uint256 end) {
        start = pos;
        while (start < v.length && v[start] == " ") ++start;
        end = start;
        while (end < v.length && v[end] != " ") ++end;
    }

    /// @dev Copy `v[start:end]`. Assumes `start <= end <= v.length`.
    function _slice(bytes memory v, uint256 start, uint256 end) private pure returns (bytes memory ret) {
        ret = new bytes(end - start);
        assembly ("memory-safe") {
            mcopy(add(ret, 32), add(add(v, 32), start), sub(end, start))
        }
    }
}
