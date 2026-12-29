// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IContextResolver} from "./interfaces/IContextResolver.sol";
import {LibContext} from "./libraries/LibContext.sol";
import {LibGateway} from "./libraries/LibGateway.sol";
import {Ownable} from "./vendor/openzeppelin/Ownable.sol";
import {OffchainLookup} from "ens-std/EIP3668.sol";
import {COIN_TYPE_DEFAULT, COIN_TYPE_ETH, ENSIP19} from "ens-std/ENSIP19.sol";
import {ISharedResolver} from "ens-std/IRecordResolver.sol";
import {IRegistry} from "ens-std/IRegistry.sol";
import {
    IABIResolver,
    IABISetter,
    IAddrResolver,
    IAddressResolver,
    IAddressSetter,
    IContentHashResolver,
    IContenthashSetter,
    IDataResolver,
    IDataSetter,
    IExtendedResolver,
    IHasAddressResolver,
    IInterfaceResolver,
    IInterfaceSetter,
    IMulticallable,
    INameResolver,
    INameSetter,
    ITextResolver,
    ITextSetter,
    ResolverFeatures
} from "ens-std/IResolverProfiles.sol";
import {IERC165, IERC7996} from "ens-std/IStandards.sol";
import {LibIntrospection} from "ens-std/LibIntrospection.sol";
import {LibResolution} from "ens-std/LibResolution.sol";
import {NameCoder} from "ens-std/NameCoder.sol";

/// @notice SharedResolver with an offchain fallback that each name configures for itself.
///
/// Every record is answered onchain if it can be. A missing record is asked from the gateway in the
/// context of the name, unless the record or the name is onchain-only.
/// Without a context, this is a SharedResolver: a missing record is null.
///
/// The context is the text record `ccip-context`: `<signer> <url> [<url>...]` (see `LibContext`).
/// Names without their own use the one from the nearest name above that also uses this resolver.
///
/// Setters, approvals, and ownership are the same as SharedResolver
/// (https://github.com/ensdomains/contracts-v2/pull/421).
///
/// The owner of this contract can give it a primary name, and nothing else: it has no control over names or records.
///
contract ContextResolver is Ownable, IContextResolver, IAddrResolver, IAddressResolver, IERC165, IERC7996 {
    ////////////////////////////////////////////////////////////////////////
    // Types
    ////////////////////////////////////////////////////////////////////////

    struct Record {
        bool onchainOnly;
        bytes contenthash;
        string name;
        mapping(uint256 coinType => bytes addressBytes) addresses;
        mapping(string key => string value) texts;
        mapping(string key => bytes value) datas;
        mapping(uint256 contentType => bytes value) abis;
        mapping(bytes4 interfaceId => address implementer) interfaces;
        mapping(bytes32 recordKey => bool) onchainOnlyKeys;
    }

    struct RecordPointer {
        uint256 version;
        mapping(uint256 version => Record record) records;
    }

    /// @dev The state of `resolve()`: what is known onchain, and what is left to ask.
    struct Lookup {
        bool multi; // data is multicall()
        bytes[] results; // answers, null for missing
        bool[] missing; // which results to ask from the gateway
        uint256 missingCount; // if 0, nothing to ask
        bytes request;
        bytes signer;
        string[] urls;
    }

    ////////////////////////////////////////////////////////////////////////
    // Constants & Immutables
    ////////////////////////////////////////////////////////////////////////

    /// @notice The text record with the context.
    string public constant CONTEXT_KEY = "ccip-context";

    /// @notice The ENSv2 Root Registry contract.
    IRegistry public immutable ROOT_REGISTRY;

    ////////////////////////////////////////////////////////////////////////
    // Storage
    ////////////////////////////////////////////////////////////////////////

    /// @dev Mapping from `node` to `RecordPointer`.
    mapping(bytes32 node => RecordPointer pointer) internal _pointers;

    /// @dev Mapping from `(owner, operator, node)` to approval state.
    mapping(address owner => mapping(address operator => mapping(bytes32 node => bool approved))) internal _approvals;

    ////////////////////////////////////////////////////////////////////////
    // Initialization
    ////////////////////////////////////////////////////////////////////////

    /// @param rootRegistry The ENSv2 Root Registry contract.
    /// @param initialOwner The account that can name this contract.
    constructor(IRegistry rootRegistry, address initialOwner) Ownable(initialOwner) {
        ROOT_REGISTRY = rootRegistry;
        emit ResolverCreated();
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC165).interfaceId || interfaceId == type(IERC7996).interfaceId
            || interfaceId == type(IExtendedResolver).interfaceId || interfaceId == type(IContextResolver).interfaceId
            || interfaceId == type(ISharedResolver).interfaceId || interfaceId == type(IMulticallable).interfaceId
            || interfaceId == type(IAddrResolver).interfaceId || interfaceId == type(IAddressResolver).interfaceId
            || interfaceId == type(IABISetter).interfaceId || interfaceId == type(IAddressSetter).interfaceId
            || interfaceId == type(IContenthashSetter).interfaceId || interfaceId == type(IDataSetter).interfaceId
            || interfaceId == type(IInterfaceSetter).interfaceId || interfaceId == type(INameSetter).interfaceId
            || interfaceId == type(ITextSetter).interfaceId;
    }

    /// @inheritdoc IERC7996
    function supportsFeature(bytes4 feature) external pure returns (bool) {
        return feature == ResolverFeatures.RESOLVE_MULTICALL;
    }

    ////////////////////////////////////////////////////////////////////////
    // Setters
    ////////////////////////////////////////////////////////////////////////

    /// @inheritdoc ISharedResolver
    function approve(bytes calldata name, address operator, bool approved) external {
        bytes32 node = NameCoder.namehash(name, 0);
        _ensureLinked(node, name);
        _approvals[msg.sender][operator][node] = approved;
        emit ApprovalUpdated(uint256(node), msg.sender, operator, approved);
    }

    /// @inheritdoc ISharedResolver
    /// @dev Includes the context and the onchain-only settings.
    function clear(bytes calldata name) external {
        bytes32 node = _checkAuth(name);
        if (_pointers[node].version > 0) {
            ++_pointers[node].version;
            emit Cleared(uint256(node));
        }
    }

    /// @inheritdoc IContextResolver
    function setOnchainOnly(bytes calldata name, bool onchainOnly) external {
        bytes32 node = _ensureRecord(name);
        _record(node).onchainOnly = onchainOnly;
        emit OnchainOnlyUpdated(uint256(node), onchainOnly);
    }

    /// @inheritdoc IContextResolver
    function setRecordOnchainOnly(bytes calldata name, bytes calldata data, bool onchainOnly) external {
        bytes32 key = recordKey(data);
        bytes32 node = _ensureRecord(name);
        _record(node).onchainOnlyKeys[key] = onchainOnly;
        emit RecordOnchainOnlyUpdated(uint256(node), key, data, onchainOnly);
    }

    /// @inheritdoc IABISetter
    function setABI(bytes calldata name, uint256 contentType, bytes calldata value) external {
        if (contentType == 0 || (contentType - 1) & contentType != 0) {
            revert InvalidContentType(contentType);
        }
        bytes32 node = _ensureRecord(name);
        _record(node).abis[contentType] = value;
        emit ABIUpdated(uint256(node), contentType);
    }

    /// @inheritdoc IAddressSetter
    function setAddress(bytes calldata name, uint256 coinType, bytes calldata addressBytes) external {
        if (addressBytes.length != 0 && addressBytes.length != 20 && ENSIP19.isEVMCoinType(coinType)) {
            revert InvalidEVMAddress(addressBytes);
        }
        bytes32 node = _ensureRecord(name);
        _record(node).addresses[coinType] = addressBytes;
        emit AddressUpdated(uint256(node), coinType, addressBytes);
    }

    /// @inheritdoc IContenthashSetter
    function setContenthash(bytes calldata name, bytes calldata hash) external {
        bytes32 node = _ensureRecord(name);
        _record(node).contenthash = hash;
        emit ContenthashUpdated(uint256(node), hash);
    }

    /// @inheritdoc IDataSetter
    function setData(bytes calldata name, string calldata key, bytes calldata value) external {
        bytes32 node = _ensureRecord(name);
        _record(node).datas[key] = value;
        emit DataUpdated(uint256(node), key, key, value);
    }

    /// @inheritdoc IInterfaceSetter
    function setInterface(bytes calldata name, bytes4 interfaceId, address implementer) external {
        bytes32 node = _ensureRecord(name);
        _record(node).interfaces[interfaceId] = implementer;
        emit InterfaceUpdated(uint256(node), interfaceId, implementer);
    }

    /// @inheritdoc INameSetter
    function setName(bytes calldata name, string calldata primaryName) external {
        bytes32 node = _ensureRecord(name);
        _record(node).name = primaryName;
        emit NameUpdated(uint256(node), primaryName);
    }

    /// @inheritdoc ITextSetter
    /// @dev Reverts `InvalidContext` if `key` is `ccip-context` and `value` is not a context or empty.
    function setText(bytes calldata name, string calldata key, string calldata value) external {
        if (bytes(value).length > 0 && _isContextKey(key)) {
            LibContext.parse(bytes(value));
        }
        bytes32 node = _ensureRecord(name);
        _record(node).texts[key] = value;
        emit TextUpdated(uint256(node), key, key, value);
    }

    /// @notice Same as `multicall()`.
    /// @dev The node is ignored, for interface compatibility.
    /// @param calls The calls to make.
    /// @return The results of the calls.
    function multicallWithNodeCheck(bytes32, bytes[] calldata calls) external returns (bytes[] memory) {
        return multicall(calls);
    }

    /// @inheritdoc IMulticallable
    /// @notice Perform multiple write operations.
    /// @dev Reverts with first error.
    /// @param calls The calls to make.
    /// @return results The results of the calls.
    function multicall(bytes[] calldata calls) public returns (bytes[] memory results) {
        results = new bytes[](calls.length);
        for (uint256 i; i < calls.length; ++i) {
            (bool ok, bytes memory v) = address(this).delegatecall(calls[i]);
            if (!ok) _revert(v);
            results[i] = v;
        }
    }

    ////////////////////////////////////////////////////////////////////////
    // Resolution
    ////////////////////////////////////////////////////////////////////////

    /// @inheritdoc IExtendedResolver
    /// @notice Resolve `name`, onchain first.
    ///         Callers should enable EIP-3668.
    /// @dev The first argument of each profile (`bytes32 node`) is ignored.
    ///      Reverts `OffchainLookup` if a record is missing and there is a gateway to ask.
    ///      The gateway is only asked for what is missing, eg. `multicall([a, b, c])` with `b` onchain
    ///      requests `resolve(name, multicall([a, c]))`.
    function resolve(bytes calldata name, bytes calldata data) external view returns (bytes memory) {
        Lookup memory lu = _lookup(name, data);
        if (lu.missingCount == 0) return _answer(lu);
        revert OffchainLookup(address(this), lu.urls, lu.request, this.resolveCallback.selector, abi.encode(name, data));
    }

    /// @notice CCIP-Read callback for `resolve()`.
    /// @dev Everything but the question is read again, so `extraData` is not trusted: the answer is onchain, or signed
    ///      by the signer in the current context. If the records changed after `resolve()`, this may revert
    ///      `InvalidResponseSignature` since the request is different.
    /// @param response The response from the gateway.
    /// @param extraData The contextual data passed from `resolve()`.
    /// @return The ABI-encoded answer.
    function resolveCallback(bytes calldata response, bytes calldata extraData) external view returns (bytes memory) {
        (bytes memory name, bytes memory data) = abi.decode(extraData, (bytes, bytes));
        Lookup memory lu = _lookup(name, data);
        if (lu.missingCount == 0) return _answer(lu);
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
        return _answer(lu);
    }

    /// @inheritdoc IContextResolver
    function resolveOnchain(bytes calldata name, bytes calldata data)
        external
        view
        returns (bytes memory result, bool isFinal)
    {
        Record storage r = _record(NameCoder.namehash(name, 0));
        bytes4 selector = bytes4(data);
        if (selector == IAddrResolver.addr.selector) {
            bytes memory v = _getAddress(r, COIN_TYPE_ETH);
            (result, isFinal) = (abi.encode(address(bytes20(v))), v.length > 0);
        } else if (selector == IAddressResolver.addr.selector) {
            (, uint256 coinType) = abi.decode(data[4:], (bytes32, uint256));
            bytes memory v = _getAddress(r, coinType);
            (result, isFinal) = (abi.encode(v), v.length > 0);
        } else if (selector == IHasAddressResolver.hasAddr.selector) {
            (, uint256 coinType) = abi.decode(data[4:], (bytes32, uint256));
            // the default address isn't an address for this coin type, but it is the answer of `addr()`
            (result, isFinal) = (abi.encode(r.addresses[coinType].length > 0), _getAddress(r, coinType).length > 0);
        } else if (selector == ITextResolver.text.selector) {
            (, string memory key) = abi.decode(data[4:], (bytes32, string));
            string memory v = r.texts[key];
            // the context can't come from the gateway it names
            (result, isFinal) = (abi.encode(v), bytes(v).length > 0 || _isContextKey(key));
        } else if (selector == IDataResolver.data.selector) {
            (, string memory key) = abi.decode(data[4:], (bytes32, string));
            bytes memory v = r.datas[key];
            (result, isFinal) = (abi.encode(v), v.length > 0);
        } else if (selector == IContentHashResolver.contenthash.selector) {
            bytes memory v = r.contenthash;
            (result, isFinal) = (abi.encode(v), v.length > 0);
        } else if (selector == INameResolver.name.selector) {
            string memory v = r.name;
            (result, isFinal) = (abi.encode(v), bytes(v).length > 0);
        } else if (selector == IABIResolver.ABI.selector) {
            (, uint256 contentTypes) = abi.decode(data[4:], (bytes32, uint256));
            (uint256 contentType, bytes memory v) = _getABI(r, contentTypes);
            (result, isFinal) = (abi.encode(contentType, v), contentType > 0);
        } else if (selector == IInterfaceResolver.interfaceImplementer.selector) {
            (, bytes4 interfaceId) = abi.decode(data[4:], (bytes32, bytes4));
            address v = _getImplementer(r, interfaceId);
            (result, isFinal) = (abi.encode(v), v != address(0));
        } else {
            revert UnsupportedResolverProfile(selector);
        }
        isFinal = isFinal || r.onchainOnly || r.onchainOnlyKeys[recordKey(data)];
    }

    /// @notice Legacy `addr()` for callers without ENSIP-10, eg. an "ENS1" TXT record that names its resolver.
    /// @dev Only answers from onchain data: without the name, a gateway can't be asked.
    /// @param node The namehash.
    /// @return The address, or null if missing.
    function addr(bytes32 node) external view returns (address payable) {
        return payable(address(bytes20(_getAddress(_record(node), COIN_TYPE_ETH))));
    }

    /// @notice Legacy `addr(coinType)` for callers without ENSIP-10.
    /// @dev Only answers from onchain data: without the name, a gateway can't be asked.
    /// @param node The namehash.
    /// @param coinType The coin type.
    /// @return The encoded address, or empty if missing.
    function addr(bytes32 node, uint256 coinType) external view returns (bytes memory) {
        return _getAddress(_record(node), coinType);
    }

    ////////////////////////////////////////////////////////////////////////
    // Getters
    ////////////////////////////////////////////////////////////////////////

    /// @inheritdoc ISharedResolver
    function canModifyName(bytes calldata name, address operator) external view returns (bool) {
        return _canModifyNode(ownerOf(name), operator, NameCoder.namehash(name, 0));
    }

    /// @inheritdoc ISharedResolver
    function isApproved(bytes calldata name, address owner, address operator) external view returns (bool) {
        return _approvals[owner][operator][NameCoder.namehash(name, 0)];
    }

    /// @inheritdoc IContextResolver
    function isOnchainOnly(bytes calldata name) external view returns (bool) {
        return _record(NameCoder.namehash(name, 0)).onchainOnly;
    }

    /// @inheritdoc IContextResolver
    function isRecordOnchainOnly(bytes calldata name, bytes calldata data) external view returns (bool) {
        return _record(NameCoder.namehash(name, 0)).onchainOnlyKeys[recordKey(data)];
    }

    /// @inheritdoc ISharedResolver
    function ownerOf(bytes calldata name) public view returns (address owner) {
        (owner,) = LibResolution.findNearestOwner(ROOT_REGISTRY, name, 0);
    }

    /// @inheritdoc IContextResolver
    function findContext(bytes memory name) public view returns (string memory context, uint256 offset) {
        uint256[] memory offsets = NameCoder.labelOffsets(name, 0);
        IRegistry registry = ROOT_REGISTRY;
        address resolver;
        bytes32 node;
        for (uint256 i = offsets.length; i > 0;) {
            uint256 off = offsets[--i];
            string memory label = NameCoder.labelAt(name, off);
            node = NameCoder.childhash(node, NameCoder.labelhash(label));
            if (address(registry) != address(0)) {
                address res = LibResolution.getResolver(registry, label);
                if (res != address(0)) resolver = res; // otherwise, same as parent (ENSIP-10)
                registry = LibResolution.getSubregistry(registry, label);
            }
            // ignore what was left behind by names that use another resolver now
            if (resolver != address(this)) continue;
            Record storage r = _record(node);
            if (bytes(r.texts[CONTEXT_KEY]).length > 0) {
                (context, offset) = (r.texts[CONTEXT_KEY], off);
            } else if (r.onchainOnly) {
                (context, offset) = ("", 0);
            }
        }
    }

    /// @inheritdoc IContextResolver
    function recordKey(bytes calldata data) public pure returns (bytes32) {
        bytes4 selector = bytes4(data);
        if (selector == IAddrResolver.addr.selector) {
            return keccak256(abi.encode(IAddressResolver.addr.selector, COIN_TYPE_ETH));
        } else if (selector == IAddressResolver.addr.selector || selector == IHasAddressResolver.hasAddr.selector) {
            (, uint256 coinType) = abi.decode(data[4:], (bytes32, uint256));
            return keccak256(abi.encode(IAddressResolver.addr.selector, coinType));
        } else if (selector == ITextResolver.text.selector || selector == IDataResolver.data.selector) {
            (, string memory key) = abi.decode(data[4:], (bytes32, string));
            return keccak256(abi.encode(selector, key));
        } else if (selector == IInterfaceResolver.interfaceImplementer.selector) {
            (, bytes4 interfaceId) = abi.decode(data[4:], (bytes32, bytes4));
            return keccak256(abi.encode(selector, interfaceId));
        } else if (
            selector == IContentHashResolver.contenthash.selector || selector == INameResolver.name.selector
                || selector == IABIResolver.ABI.selector // any content type
        ) {
            return keccak256(abi.encode(selector));
        } else {
            revert UnsupportedResolverProfile(selector);
        }
    }

    ////////////////////////////////////////////////////////////////////////
    // Internal Functions
    ////////////////////////////////////////////////////////////////////////

    /// @dev Answer `data` onchain and prepare the request for the rest.
    ///      This is deterministic, so `resolve()` and `resolveCallback()` get the same request.
    function _lookup(bytes memory name, bytes memory data) internal view returns (Lookup memory lu) {
        bool onchainOnly = _record(NameCoder.namehash(name, 0)).onchainOnly;
        bytes[] memory calls;
        lu.multi = bytes4(data) == IMulticallable.multicall.selector;
        if (lu.multi) {
            calls = _decodeMulticall(data);
        } else {
            calls = new bytes[](1);
            calls[0] = data;
        }
        lu.results = new bytes[](calls.length);
        lu.missing = new bool[](calls.length);
        for (uint256 i; i < calls.length; ++i) {
            uint256 gasBefore = gasleft();
            // external, to capture a revert from invalid calldata
            try this.resolveOnchain(name, calls[i]) returns (bytes memory v, bool isFinal) {
                lu.results[i] = v;
                lu.missing[i] = !isFinal;
            } catch (bytes memory err) {
                // running out of gas also reverts without data, but it only leaves 1/64 of the gas (EIP-150)
                if (err.length == 0 && gasleft() < gasBefore / 63) _revert(err);
                lu.results[i] = err;
                // the gateway may know more profiles, but not recursive multicall()
                lu.missing[i] = !onchainOnly && bytes4(err) == UnsupportedResolverProfile.selector
                    && bytes4(calls[i]) != IMulticallable.multicall.selector;
            }
            if (lu.missing[i]) ++lu.missingCount;
        }
        if (lu.missingCount == 0) return lu;
        (string memory context,) = findContext(name);
        if (bytes(context).length == 0) {
            lu.missingCount = 0; // nobody to ask
            return lu;
        }
        (lu.signer, lu.urls) = LibContext.parse(bytes(context));
        if (lu.multi) {
            bytes[] memory v = new bytes[](lu.missingCount);
            uint256 next;
            for (uint256 i; i < calls.length; ++i) {
                if (lu.missing[i]) v[next++] = calls[i];
            }
            data = abi.encodeCall(IMulticallable.multicall, (v));
        }
        lu.request = abi.encodeCall(IExtendedResolver.resolve, (name, data));
    }

    /// @dev Encode the results in the shape of the question.
    function _answer(Lookup memory lu) internal pure returns (bytes memory) {
        if (lu.multi) return abi.encode(lu.results);
        bytes memory v = lu.results[0];
        if (LibGateway.isError(v) || v.length == 0) _revert(v);
        return v;
    }

    /// @dev Check authorization and ensure record exists for `name`.
    function _ensureRecord(bytes calldata name) internal returns (bytes32 node) {
        node = _checkAuth(name);
        _ensureLinked(node, name);
    }

    /// @dev Ensure `Linked` is emit once.
    function _ensureLinked(bytes32 node, bytes calldata name) internal {
        RecordPointer storage p = _pointers[node];
        if (p.version == 0) {
            p.version = 1;
            emit Linked(uint256(node), node, name);
        }
    }

    /// @dev Determine if `operator` can modify `node`.
    function _canModifyNode(address owner, address operator, bytes32 node) internal view returns (bool can) {
        if (owner != address(0)) {
            can = owner == operator;
            if (!can) {
                mapping(bytes32 node => bool approved) storage map = _approvals[owner][operator];
                can = map[node] || map[bytes32(0)];
            }
        }
    }

    /// @dev Ensure `name` can be modified by caller.
    function _checkAuth(bytes calldata name) internal view returns (bytes32 node) {
        node = NameCoder.namehash(name, 0);
        if (!_canModifyNode(ownerOf(name), msg.sender, node)) {
            revert CannotModifyName(name);
        }
    }

    /// @dev Get the active storage record.
    function _record(bytes32 node) internal view returns (Record storage) {
        RecordPointer storage p = _pointers[node];
        return p.records[p.version];
    }

    /// @dev Determine address according to ENSIP-19.
    function _getAddress(Record storage r, uint256 coinType) internal view returns (bytes memory addressBytes) {
        addressBytes = r.addresses[coinType];
        if (addressBytes.length == 0 && ENSIP19.chainFromCoinType(coinType) > 0) {
            addressBytes = r.addresses[COIN_TYPE_DEFAULT];
        }
    }

    /// @dev Find ABI matching contentTypes filter.
    function _getABI(Record storage r, uint256 contentTypes)
        internal
        view
        returns (uint256 contentType, bytes memory value)
    {
        for (contentType = 1; contentType > 0 && contentType <= contentTypes; contentType <<= 1) {
            if ((contentType & contentTypes) != 0) {
                value = r.abis[contentType];
                if (value.length > 0) {
                    return (contentType, value);
                }
            }
        }
        return (0, "");
    }

    /// @dev Find the implementer, which may be `addr()` according to its ERC-165.
    function _getImplementer(Record storage r, bytes4 interfaceId) internal view returns (address implementer) {
        implementer = r.interfaces[interfaceId];
        if (implementer == address(0)) {
            address pointer = address(bytes20(_getAddress(r, COIN_TYPE_ETH)));
            if (LibIntrospection.supportsInterface(pointer, interfaceId)) {
                implementer = pointer;
            }
        }
    }

    /// @dev Determine if `key` is the text record with the context.
    function _isContextKey(string memory key) internal pure returns (bool) {
        return keccak256(bytes(key)) == keccak256(bytes(CONTEXT_KEY));
    }

    /// @dev Decode `multicall(bytes[])` calldata.
    function _decodeMulticall(bytes memory data) internal pure returns (bytes[] memory) {
        bytes memory args = new bytes(data.length - 4);
        assembly ("memory-safe") {
            mcopy(add(args, 32), add(data, 36), mload(args))
        }
        return abi.decode(args, (bytes[]));
    }

    /// @dev Revert with `v`.
    function _revert(bytes memory v) internal pure {
        assembly ("memory-safe") {
            revert(add(v, 32), mload(v))
        }
    }
}
