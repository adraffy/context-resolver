// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

import {LibSigner} from "./LibSigner.sol";

/// @dev https://eips.ethereum.org/EIPS/eip-3668
///      Error selector: `0x556f1830`
error OffchainLookup(address sender, string[] urls, bytes callData, bytes4 callbackFunction, bytes extraData);

/// @dev The "ENS" signed gateway response, from ensdomains/offchain-resolver `SignatureVerifier.sol`,
///      except the signer is given (ERC-7913) instead of recovered.
///
///      * hash: `keccak256(0x1900 || resolver || expires || keccak256(request) || keccak256(result))`
///      * response: `abi.encode(bytes result, uint64 expires, bytes signature)`
///
///      `result` is what `resolve()` returns: the ABI-encoded record, or error data.
///
library LibGateway {
    /// @notice The gateway response is stale.
    /// @dev Error selector: `0xbd5e8a47`
    error ResponseExpired(uint64 expires);

    /// @notice The gateway response was not signed by `signer`, or not for this resolver and request.
    /// @dev Error selector: `0x15619111`
    error InvalidResponseSignature(bytes signer);

    /// @notice The gateway response was signed, but does not answer the request.
    /// @dev Error selector: `0xf86195e3`
    error InvalidResponseResult(bytes result);

    /// @dev Compute the hash the gateway signs.
    /// @param resolver The contract that verifies the response.
    /// @param expires The last timestamp the response is valid.
    /// @param request The calldata sent to the gateway.
    /// @param result The answer.
    function responseHash(address resolver, uint64 expires, bytes memory request, bytes memory result)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(abi.encodePacked(hex"1900", resolver, expires, keccak256(request), keccak256(result)));
    }

    /// @dev Verify a response addressed to this contract.
    ///      Reverts `ResponseExpired` or `InvalidResponseSignature`.
    /// @param signer The ERC-7913 signer.
    /// @param request The calldata sent to the gateway.
    /// @param response The response from the gateway.
    /// @return result The answer.
    function verify(bytes memory signer, bytes memory request, bytes calldata response)
        internal
        view
        returns (bytes memory result)
    {
        uint64 expires;
        bytes memory signature;
        (result, expires, signature) = abi.decode(response, (bytes, uint64, bytes));
        if (expires < block.timestamp) revert ResponseExpired(expires);
        if (!LibSigner.isValidSignature(signer, responseHash(address(this), expires, request, result), signature)) {
            revert InvalidResponseSignature(signer);
        }
    }

    /// @dev Determine if `result` is error data: a selector and ABI-encoded arguments.
    function isError(bytes memory result) internal pure returns (bool) {
        return result.length & 31 == 4;
    }

    /// @dev Revert with `result` if it is error data, otherwise return it.
    function unwrap(bytes memory result) internal pure returns (bytes memory) {
        if (isError(result)) {
            // a gateway may not start another lookup in the name of this contract
            if (bytes4(result) == OffchainLookup.selector) revert InvalidResponseResult(result);
            assembly ("memory-safe") {
                revert(add(result, 32), mload(result))
            }
        }
        return result;
    }
}
