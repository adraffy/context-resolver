// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ContextDNSResolver} from "../src/ContextDNSResolver.sol";
import {LibContext} from "../src/libraries/LibContext.sol";
import {LibGateway} from "../src/libraries/LibGateway.sol";
import {EIP3668} from "ens-std/EIP3668.sol";
import {IExtendedDNSResolver, ITextResolver, ResolverFeatures} from "ens-std/IResolverProfiles.sol";
import {LibIntrospection} from "ens-std/LibIntrospection.sol";
import {NameCoder} from "ens-std/NameCoder.sol";
import {MockOffchainDNSResolver} from "./mocks/MockOffchainDNSResolver.sol";
import {ResolverTest} from "./ResolverTest.sol";

contract ContextDNSResolverTest is ResolverTest {
    error UnreachableName(bytes name);

    ContextDNSResolver resolver = new ContextDNSResolver(makeAddr("namer"));

    bytes name = NameCoder.encode("raffy.xyz");
    bytes avatar = abi.encodeCall(ITextResolver.text, (bytes32(0), "avatar"));

    function _call(string memory context) internal view returns (bytes memory) {
        return abi.encodeCall(IExtendedDNSResolver.resolve, (name, avatar, bytes(context)));
    }

    function test_supports() external view {
        assertTrue(LibIntrospection.supportsInterface(address(resolver), type(IExtendedDNSResolver).interfaceId));
        assertTrue(resolver.supportsFeature(ResolverFeatures.RESOLVE_MULTICALL));
    }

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
