// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

import {LibContext} from "./LibContext.sol";
import {LibGateway} from "./LibGateway.sol";
import {IExtendedResolver, IMulticallable} from "ens-std/IResolverProfiles.sol";

/// @dev A question for `resolve()`, where the contract answers what it can, and the gateway the rest.
///
///      1. `create()`, then set `results`, and `missing` for what to ask from the gateway.
///      2. `prepare()` the request, if anything is missing.
///      3. `finish()` with the response, or `answer()` if nothing is missing.
///
///      The gateway is only asked for what is missing, eg. `multicall([a, b, c])` with a known `b`
///      requests `resolve(name, multicall([a, c]))`.
///
library LibLookup {
    /// @dev The state of `resolve()`: what is known, and what is left to ask.
    struct Lookup {
        bool multi; // data is multicall()
        bytes[] calls; // the questions, 1 if not multicall()
        bytes[] results; // answers, null for missing
        bool[] missing; // which results to ask from the gateway
        uint256 missingCount; // if 0, nothing to ask
        bytes request;
        bytes signer;
        string[] urls;
    }

    /// @dev Split `data` into its calls.
    /// @param data The resolver profile calldata, or a `multicall()` of them.
    function create(bytes memory data) internal pure returns (Lookup memory lu) {
        lu.multi = bytes4(data) == IMulticallable.multicall.selector;
        if (lu.multi) {
            lu.calls = _decodeMulticall(data);
        } else {
            lu.calls = new bytes[](1);
            lu.calls[0] = data;
        }
        lu.results = new bytes[](lu.calls.length);
        lu.missing = new bool[](lu.calls.length);
    }

    /// @dev Prepare the request for what is missing.
    ///      Reverts `InvalidContext`.
    /// @param lu The lookup.
    /// @param name The DNS-encoded name.
    /// @param context The signer and gateways.
    function prepare(Lookup memory lu, bytes memory name, bytes memory context) internal pure {
        (lu.signer, lu.urls) = LibContext.parse(context);
        bytes memory data;
        if (lu.multi) {
            bytes[] memory v = new bytes[](lu.missingCount);
            uint256 next;
            for (uint256 i; i < lu.calls.length; ++i) {
                if (lu.missing[i]) v[next++] = lu.calls[i];
            }
            data = abi.encodeCall(IMulticallable.multicall, (v));
        } else {
            data = lu.calls[0];
        }
        lu.request = abi.encodeCall(IExtendedResolver.resolve, (name, data));
    }

    /// @dev Verify the response, and put its answers in place of what is missing.
    /// @param lu The lookup, after `prepare()`.
    /// @param response The response from the gateway.
    /// @return The ABI-encoded answer.
    function finish(Lookup memory lu, bytes calldata response) internal view returns (bytes memory) {
        bytes memory result = LibGateway.verify(lu.signer, lu.request, response);
        if (!lu.multi) return LibGateway.unwrap(result);
        bool failed = LibGateway.isError(result); // eg. UnreachableName, for every missing record
        bytes[] memory answers;
        if (!failed) {
            answers = abi.decode(result, (bytes[]));
            if (answers.length != lu.missingCount) revert LibGateway.InvalidResponseResult(result);
        }
        uint256 next;
        for (uint256 i; i < lu.results.length; ++i) {
            if (lu.missing[i]) lu.results[i] = failed ? result : answers[next++];
        }
        return answer(lu);
    }

    /// @dev Encode the results in the shape of the question.
    function answer(Lookup memory lu) internal pure returns (bytes memory) {
        if (lu.multi) return abi.encode(lu.results);
        bytes memory v = lu.results[0];
        if (LibGateway.isError(v) || v.length == 0) {
            assembly ("memory-safe") {
                revert(add(v, 32), mload(v))
            }
        }
        return v;
    }

    /// @dev Decode `multicall(bytes[])` calldata.
    function _decodeMulticall(bytes memory data) private pure returns (bytes[] memory) {
        bytes memory args = new bytes(data.length - 4);
        assembly ("memory-safe") {
            mcopy(add(args, 32), add(data, 36), mload(args))
        }
        return abi.decode(args, (bytes[]));
    }
}
