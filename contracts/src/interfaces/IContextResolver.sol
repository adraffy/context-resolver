// SPDX-License-Identifier: MIT
pragma solidity >=0.8.13;

import {ISharedResolver} from "ens-std/IRecordResolver.sol";

/// @notice A shared resolver that answers what it can onchain, and the rest from the gateway in its context.
/// @dev Interface selector: `0x174adc0c`
interface IContextResolver is ISharedResolver {
    ////////////////////////////////////////////////////////////////////////
    // Events
    ////////////////////////////////////////////////////////////////////////

    /// @notice All records of a name were made onchain-only, or not.
    /// @param recordId The record ID.
    /// @param onchainOnly If `true`, the name is never resolved offchain.
    event OnchainOnlyUpdated(uint256 indexed recordId, bool onchainOnly);

    /// @notice One record of a name was made onchain-only, or not.
    /// @param recordId The record ID.
    /// @param key The record key (see `recordKey()`).
    /// @param data The resolver profile calldata that identifies the record.
    /// @param onchainOnly If `true`, the record is never resolved offchain.
    event RecordOnchainOnlyUpdated(uint256 indexed recordId, bytes32 indexed key, bytes data, bool onchainOnly);

    ////////////////////////////////////////////////////////////////////////
    // Functions
    ////////////////////////////////////////////////////////////////////////

    /// @notice Never resolve `name` offchain: missing records are null.
    ///         Names below it do not inherit a context from above it.
    /// @param name The DNS-encoded name.
    /// @param onchainOnly The new state.
    function setOnchainOnly(bytes calldata name, bool onchainOnly) external;

    /// @notice Never resolve one record of `name` offchain: if missing, it is explicitly null.
    /// @param name The DNS-encoded name.
    /// @param data The resolver profile calldata that identifies the record, eg. `text(0, "avatar")`.
    ///             The node is ignored.
    /// @param onchainOnly The new state.
    function setRecordOnchainOnly(bytes calldata name, bytes calldata data, bool onchainOnly) external;

    /// @notice Determine if `name` is never resolved offchain.
    /// @param name The DNS-encoded name.
    function isOnchainOnly(bytes calldata name) external view returns (bool);

    /// @notice Determine if one record of `name` is never resolved offchain, regardless of `isOnchainOnly(name)`.
    /// @param name The DNS-encoded name.
    /// @param data The resolver profile calldata that identifies the record.
    function isRecordOnchainOnly(bytes calldata name, bytes calldata data) external view returns (bool);

    /// @notice Find the context that applies to `name`: its own, or from the nearest name above it
    ///         that uses this resolver.
    /// @param name The DNS-encoded name.
    /// @return context The context, or empty if there is none: then `name` is resolved onchain.
    /// @return offset The offset into `name` of the name that has the context.
    function findContext(bytes calldata name) external view returns (string memory context, uint256 offset);

    /// @notice Answer one record from onchain data.
    ///         `text("ccip-context")` is the same as `findContext(name)`, so it may be inherited.
    ///         Reverts `UnsupportedResolverProfile` if it can only exist offchain.
    /// @param name The DNS-encoded name.
    /// @param data The resolver profile calldata. Not `multicall()`.
    /// @return result The ABI-encoded record, null if missing.
    /// @return isFinal If `false`, the record is missing and `resolve()` asks the gateway, if there is one.
    function resolveOnchain(bytes calldata name, bytes calldata data)
        external
        view
        returns (bytes memory result, bool isFinal);

    /// @notice Compute the key of the record requested by `data`.
    ///         `addr(node)`, `addr(node, 60)`, and `hasAddr(node, 60)` are the same record.
    ///         Reverts `UnsupportedResolverProfile` if not an onchain profile.
    /// @param data The resolver profile calldata.
    function recordKey(bytes calldata data) external pure returns (bytes32);
}
