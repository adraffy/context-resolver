// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {LibContext} from "./libraries/LibContext.sol";
import {LibLookup} from "./libraries/LibLookup.sol";
import {Ownable} from "./vendor/openzeppelin/Ownable.sol";
import {OffchainLookup} from "ens-std/EIP3668.sol";
import {IRecordResolver} from "ens-std/IRecordResolver.sol";
import {IExtendedDNSResolver, IMulticallable, ITextResolver, ResolverFeatures} from "ens-std/IResolverProfiles.sol";
import {IERC165, IERC7996} from "ens-std/IStandards.sol";

/// @notice Resolver for DNS names that answers from the gateway named in the DNSSEC "ENS1" TXT record.
///
/// DNS TXT record format: `ENS1 <this contract> <context>`.
///
/// Context format: `<signer> <url> [<url>...]` (see `LibContext`), the same as the `ccip-context`
/// text record of `ContextResolver`.
///
/// There are no onchain records, but `text("ccip-context")` is answered with the context, without asking the gateway.
/// The owner of this contract can give it a primary name, and nothing else.
///
/// The callback has nothing onchain to check the context against: its answer is only as good as the
/// `extraData` it is given, which EIP-3668 clients and calling contracts must relay unmodified.
///
contract ContextDNSResolver is Ownable, IExtendedDNSResolver, IERC165, IERC7996 {
    using LibLookup for LibLookup.Lookup;

    /// @param initialOwner The account that can name this contract.
    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC165).interfaceId || interfaceId == type(IERC7996).interfaceId
            || interfaceId == type(IExtendedDNSResolver).interfaceId;
    }

    /// @inheritdoc IERC7996
    function supportsFeature(bytes4 feature) external pure returns (bool) {
        return feature == ResolverFeatures.RESOLVE_MULTICALL || feature == LibContext.FEATURE;
    }

    /// @inheritdoc IExtendedDNSResolver
    /// @notice Resolve `name` offchain.
    ///         Callers should enable EIP-3668.
    /// @dev Reverts `OffchainLookup`, unless `data` only asks for the context. Reverts `InvalidContext`.
    /// @param name The DNS-encoded name.
    /// @param data The resolver profile calldata, or a `multicall()` of them.
    /// @param context The signer and gateways.
    function resolve(bytes calldata name, bytes calldata data, bytes calldata context)
        external
        view
        returns (bytes memory)
    {
        LibLookup.Lookup memory lu = _lookup(name, data, context);
        if (lu.missingCount == 0) return lu.answer();
        revert OffchainLookup(
            address(this),
            lu.urls,
            lu.request,
            this.resolveCallback.selector,
            // the ENSv1 `OffchainDNSResolver` requires `(bytes, address)` and replaces the address with its own
            abi.encode(abi.encode(name, data, context), address(this))
        );
    }

    /// @notice CCIP-Read callback for `resolve()`.
    /// @param response The response from the gateway.
    /// @param extraData The contextual data passed from `resolve()`.
    /// @return The ABI-encoded answer.
    function resolveCallback(bytes calldata response, bytes calldata extraData) external view returns (bytes memory) {
        (bytes memory carry,) = abi.decode(extraData, (bytes, address));
        (bytes memory name, bytes memory data, bytes memory context) = abi.decode(carry, (bytes, bytes, bytes));
        LibLookup.Lookup memory lu = _lookup(name, data, context);
        if (lu.missingCount == 0) return lu.answer();
        return lu.finish(response);
    }

    /// @dev Answer the context, and prepare the request for the rest.
    ///      This is deterministic, so `resolve()` and `resolveCallback()` get the same request.
    function _lookup(bytes memory name, bytes memory data, bytes memory context)
        internal
        pure
        returns (LibLookup.Lookup memory lu)
    {
        lu = LibLookup.create(data);
        for (uint256 i; i < lu.calls.length; ++i) {
            if (_isContextCall(lu.calls[i])) {
                lu.results[i] = abi.encode(context);
            } else if (bytes4(lu.calls[i]) == IMulticallable.multicall.selector) {
                // recursive: otherwise, the gateway could answer the context
                lu.results[i] = abi.encodeWithSelector(
                    IRecordResolver.UnsupportedResolverProfile.selector, IMulticallable.multicall.selector
                );
            } else {
                lu.missing[i] = true;
                ++lu.missingCount;
            }
        }
        if (lu.missingCount > 0) lu.prepare(name, context);
    }

    /// @dev Determine if `data` is `text(node, "ccip-context")`, for any node.
    ///      Only in the standard ABI encoding: the caller chooses it, so another one only affects the caller.
    function _isContextCall(bytes memory data) internal pure returns (bool) {
        if (data.length < 36) return false;
        bytes32 node;
        assembly ("memory-safe") {
            node := mload(add(data, 36))
        }
        return keccak256(data) == keccak256(abi.encodeCall(ITextResolver.text, (node, LibContext.KEY)));
    }
}
