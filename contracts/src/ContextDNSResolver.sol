// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {LibContext} from "./libraries/LibContext.sol";
import {LibGateway} from "./libraries/LibGateway.sol";
import {Ownable} from "./vendor/openzeppelin/Ownable.sol";
import {OffchainLookup} from "ens-std/EIP3668.sol";
import {IExtendedDNSResolver, IExtendedResolver, ResolverFeatures} from "ens-std/IResolverProfiles.sol";
import {IERC165, IERC7996} from "ens-std/IStandards.sol";

/// @notice Resolver for DNS names that answers from the gateway named in the DNSSEC "ENS1" TXT record.
///
/// DNS TXT record format: `ENS1 <this contract> <context>`.
///
/// Context format: `<signer> <url> [<url>...]` (see `LibContext`), the same as the `ccip-context`
/// text record of `ContextResolver`.
///
/// There are no onchain records. The owner of this contract can give it a primary name, and nothing else.
/// With the same initial owner, it can have the same address on every chain.
///
/// The callback has nothing onchain to check the context against: its answer is only as good as the
/// `extraData` it is given, which EIP-3668 clients and calling contracts must relay unmodified.
///
contract ContextDNSResolver is Ownable, IExtendedDNSResolver, IERC165, IERC7996 {
    /// @param initialOwner The account that can name this contract.
    constructor(address initialOwner) Ownable(initialOwner) {}

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC165).interfaceId || interfaceId == type(IERC7996).interfaceId
            || interfaceId == type(IExtendedDNSResolver).interfaceId;
    }

    /// @inheritdoc IERC7996
    function supportsFeature(bytes4 feature) external pure returns (bool) {
        return feature == ResolverFeatures.RESOLVE_MULTICALL;
    }

    /// @inheritdoc IExtendedDNSResolver
    /// @notice Resolve `name` offchain.
    ///         Callers should enable EIP-3668.
    /// @dev Always reverts `OffchainLookup`, or `InvalidContext`.
    /// @param name The DNS-encoded name.
    /// @param data The resolver profile calldata, or a `multicall()` of them.
    /// @param context The signer and gateways.
    function resolve(bytes calldata name, bytes calldata data, bytes calldata context)
        external
        view
        returns (bytes memory)
    {
        (bytes memory signer, string[] memory urls) = LibContext.parse(context);
        bytes memory request = abi.encodeCall(IExtendedResolver.resolve, (name, data));
        revert OffchainLookup(
            address(this),
            urls,
            request,
            this.resolveCallback.selector,
            // the ENSv1 `OffchainDNSResolver` requires `(bytes, address)` and replaces the address with its own
            abi.encode(abi.encode(request, signer), address(this))
        );
    }

    /// @notice CCIP-Read callback for `resolve()`.
    /// @param response The response from the gateway.
    /// @param extraData The contextual data passed from `resolve()`.
    /// @return The ABI-encoded answer.
    function resolveCallback(bytes calldata response, bytes calldata extraData) external view returns (bytes memory) {
        (bytes memory carry,) = abi.decode(extraData, (bytes, address));
        (bytes memory request, bytes memory signer) = abi.decode(carry, (bytes, bytes));
        return LibGateway.unwrap(LibGateway.verify(signer, request, response));
    }
}
