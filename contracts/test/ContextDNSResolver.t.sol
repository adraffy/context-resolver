// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ContextDNSResolver} from "../src/ContextDNSResolver.sol";
import {LibContext} from "../src/libraries/LibContext.sol";
import {LibGateway} from "../src/libraries/LibGateway.sol";
import {EIP3668} from "ens-std/EIP3668.sol";
import {IRecordResolver} from "ens-std/IRecordResolver.sol";
import {IExtendedDNSResolver, IMulticallable, ITextResolver, ResolverFeatures} from "ens-std/IResolverProfiles.sol";
import {LibIntrospection} from "ens-std/LibIntrospection.sol";
import {NameCoder} from "ens-std/NameCoder.sol";
import {MockOffchainDNSResolver} from "./mocks/MockOffchainDNSResolver.sol";
import {ResolverTest} from "./ResolverTest.sol";

contract ContextDNSResolverTest is ResolverTest {
    error UnreachableName(bytes name);

    ContextDNSResolver resolver = new ContextDNSResolver(makeAddr("namer"));

    bytes name = NameCoder.encode("raffy.xyz");
    bytes avatar = abi.encodeCall(ITextResolver.text, (bytes32(0), "avatar"));

    bytes contextCall = abi.encodeCall(ITextResolver.text, (bytes32(uint256(1)), "ccip-context"));

    function _call(string memory context) internal view returns (bytes memory) {
        return _call(avatar, context);
    }

    function _call(bytes memory data, string memory context) internal view returns (bytes memory) {
        return abi.encodeCall(IExtendedDNSResolver.resolve, (name, data, bytes(context)));
    }

    function test_supports() external view {
        assertTrue(LibIntrospection.supportsInterface(address(resolver), type(IExtendedDNSResolver).interfaceId));
        assertTrue(resolver.supportsFeature(ResolverFeatures.RESOLVE_MULTICALL));
        assertTrue(resolver.supportsFeature(bytes4(keccak256("eth.ens.resolver.ccip-context"))));
        assertFalse(resolver.supportsFeature(0xffffffff));
    }

    ////////////////////////////////////////////////////////////////////////
    // text(ccip-context)
    ////////////////////////////////////////////////////////////////////////

    function test_context() external view {
        string memory context = makeContext(gateway.addr);
        assertEq(resolver.resolve(name, contextCall, bytes(context)), abi.encode(context));
        assertEq(
            resolver.resolve(name, multicallData(toArray(contextCall, contextCall)), bytes(context)),
            abi.encode(toArray(abi.encode(context), abi.encode(context)))
        );
    }

    /// @dev For debugging, it's more useful to see what's wrong.
    function test_context_invalid(bytes calldata context) external view {
        assertEq(resolver.resolve(name, contextCall, context), abi.encode(context));
    }

    function test_context_similarKey() external view {
        bytes memory data = abi.encodeCall(ITextResolver.text, (bytes32(0), "ccip-contexts"));
        EIP3668.Params memory lu = expectLookup(address(resolver), _call(data, makeContext(gateway.addr)));
        assertEq(lu.callData, resolveCall(name, data));
    }

    /// @dev The gateway isn't asked for the context, and can't answer it.
    function test_context_multicall_mixed() external view {
        string memory context = makeContext(gateway.addr);
        bytes memory data = multicallData(toArray(avatar, contextCall, avatar));
        EIP3668.Params memory lu = expectLookup(address(resolver), _call(data, context));
        assertEq(lu.callData, resolveCall(name, multicallData(toArray(avatar, avatar))));
        bytes memory answer = abi.encode(toArray(abi.encode("A"), abi.encode("B")));
        expectAnswer(
            lu,
            sign(gateway, address(resolver), lu.callData, answer),
            abi.encode(toArray(abi.encode("A"), abi.encode(context), abi.encode("B")))
        );
        bytes memory err = abi.encodeWithSelector(UnreachableName.selector, name);
        expectAnswer(
            lu, sign(gateway, address(resolver), lu.callData, err), abi.encode(toArray(err, abi.encode(context), err))
        );
        answer = abi.encode(toArray(abi.encode("A")));
        expectError(
            lu,
            sign(gateway, address(resolver), lu.callData, answer),
            abi.encodeWithSelector(LibGateway.InvalidResponseResult.selector, answer)
        );
    }

    /// @dev ENSv1 `OffchainDNSResolver` also returns an answer without a lookup.
    function test_context_throughENSv1() external {
        MockOffchainDNSResolver v1 = new MockOffchainDNSResolver();
        string memory context = makeContext(gateway.addr);
        assertEq(v1.resolve(address(resolver), name, contextCall, bytes(context)), abi.encode(context));
        bytes memory data = multicallData(toArray(contextCall, avatar));
        EIP3668.Params memory lu =
            expectLookup(address(v1), abi.encodeCall(v1.resolve, (address(resolver), name, data, bytes(context))));
        expectAnswer(
            lu,
            sign(gateway, address(resolver), lu.callData, abi.encode(toArray(abi.encode("A")))),
            abi.encode(toArray(abi.encode(context), abi.encode("A")))
        );
    }

    /// @dev Otherwise, the gateway could answer the context.
    function test_multicall_recursive() external view {
        bytes memory data = multicallData(toArray(multicallData(toArray(contextCall)), avatar));
        EIP3668.Params memory lu = expectLookup(address(resolver), _call(data, makeContext(gateway.addr)));
        assertEq(lu.callData, resolveCall(name, multicallData(toArray(avatar))));
        bytes memory err = abi.encodeWithSelector(
            IRecordResolver.UnsupportedResolverProfile.selector, IMulticallable.multicall.selector
        );
        expectAnswer(
            lu,
            sign(gateway, address(resolver), lu.callData, abi.encode(toArray(abi.encode("A")))),
            abi.encode(toArray(err, abi.encode("A")))
        );
    }

    ////////////////////////////////////////////////////////////////////////
    // Gateway
    ////////////////////////////////////////////////////////////////////////

    function test_resolve() external view {
        EIP3668.Params memory lu = expectLookup(address(resolver), _call(makeContext(gateway.addr)));
        assertEq(lu.urls.length, 1);
        assertEq(lu.urls[0], URL);
        assertEq(lu.callData, resolveCall(name, avatar));
        expectAnswer(lu, sign(gateway, address(resolver), lu.callData, abi.encode("A")), abi.encode("A"));
    }

    function test_resolve_multicall() external view {
        bytes memory data = multicallData(toArray(avatar, avatar));
        EIP3668.Params memory lu = expectLookup(
            address(resolver),
            abi.encodeCall(IExtendedDNSResolver.resolve, (name, data, bytes(makeContext(gateway.addr))))
        );
        assertEq(lu.callData, resolveCall(name, data));
        bytes memory answer = abi.encode(toArray(abi.encode("A"), abi.encode("B")));
        expectAnswer(lu, sign(gateway, address(resolver), lu.callData, answer), answer);
    }

    function test_resolve_invalidContext() external {
        vm.expectRevert(abi.encodeWithSelector(LibContext.InvalidContext.selector, ""));
        resolver.resolve(name, avatar, "");
    }

    function test_resolve_wrongSigner() external view {
        EIP3668.Params memory lu = expectLookup(address(resolver), _call(makeContext(gateway.addr)));
        expectError(
            lu,
            sign(otherGateway, address(resolver), lu.callData, abi.encode("evil")),
            abi.encodeWithSelector(LibGateway.InvalidResponseSignature.selector, abi.encodePacked(gateway.addr))
        );
    }

    function test_resolve_gatewayError() external view {
        EIP3668.Params memory lu = expectLookup(address(resolver), _call(makeContext(gateway.addr)));
        bytes memory err = abi.encodeWithSelector(UnreachableName.selector, name);
        expectError(lu, sign(gateway, address(resolver), lu.callData, err), err);
    }

    /// @dev ENSv1 `OffchainDNSResolver` repacks `extraData` as `(bytes, address)`.
    function test_resolve_throughENSv1() external {
        MockOffchainDNSResolver v1 = new MockOffchainDNSResolver();
        bytes memory context = bytes(makeContext(gateway.addr));
        EIP3668.Params memory lu =
            expectLookup(address(v1), abi.encodeCall(v1.resolve, (address(resolver), name, avatar, context)));
        assertEq(lu.callData, resolveCall(name, avatar));
        expectAnswer(lu, sign(gateway, address(resolver), lu.callData, abi.encode("A")), abi.encode("A"));
    }
}
