// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ContextResolver} from "../src/ContextResolver.sol";
import {IContextResolver} from "../src/interfaces/IContextResolver.sol";
import {LibContext} from "../src/libraries/LibContext.sol";
import {LibGateway} from "../src/libraries/LibGateway.sol";
import {EIP3668, OffchainLookup} from "ens-std/EIP3668.sol";
import {COIN_TYPE_DEFAULT, COIN_TYPE_ETH} from "ens-std/ENSIP19.sol";
import {IRecordResolver, ISharedResolver} from "ens-std/IRecordResolver.sol";
import {IRegistry} from "ens-std/IRegistry.sol";
import {
    IAddrResolver,
    IAddressResolver,
    IContentHashResolver,
    IHasAddressResolver,
    IMulticallable,
    INameResolver,
    ITextResolver
} from "ens-std/IResolverProfiles.sol";
import {LibIntrospection} from "ens-std/LibIntrospection.sol";
import {LibResolution} from "ens-std/LibResolution.sol";
import {NameCoder} from "ens-std/NameCoder.sol";
import {MockRegistry} from "./mocks/MockRegistry.sol";
import {MockFixed} from "./mocks/MockSigners.sol";
import {ResolverTest} from "./ResolverTest.sol";

contract ContextResolverTest is ResolverTest {
    error UnreachableName(bytes name);

    string constant CONTEXT_KEY = "ccip-context";

    MockRegistry rootRegistry = new MockRegistry();
    MockRegistry ethRegistry = new MockRegistry();
    MockRegistry subRegistry = new MockRegistry();
    ContextResolver resolver;

    address bob = makeAddr("bob");
    address namer = makeAddr("namer"); // owns the contract, but no names

    bytes name = NameCoder.encode("raffy.eth");
    bytes bobName = NameCoder.encode("bob.raffy.eth"); // registered to bob
    bytes wildName = NameCoder.encode("a.b.raffy.eth"); // not registered

    bytes avatar = abi.encodeCall(ITextResolver.text, (bytes32(0), "avatar"));
    bytes url = abi.encodeCall(ITextResolver.text, (bytes32(0), "url"));
    bytes contenthash = abi.encodeCall(IContentHashResolver.contenthash, (bytes32(0)));
    bytes4 constant UNKNOWN = bytes4(keccak256("unknown(bytes32)")); // a profile the contract does not have
    bytes unknown = abi.encodeWithSelector(UNKNOWN, bytes32(0));

    function setUp() external {
        resolver = new ContextResolver(rootRegistry, namer);
        rootRegistry.set("eth", address(0), address(0), ethRegistry);
        ethRegistry.set("raffy", address(this), address(resolver), subRegistry);
        subRegistry.set("bob", bob, address(resolver), IRegistry(address(0)));
        _setContext(name, gateway.addr);
    }

    function _setContext(bytes memory name_, address signer) internal {
        resolver.setText(name_, CONTEXT_KEY, makeContext(signer));
    }

    function _lookup(bytes memory name_, bytes memory data) internal view returns (EIP3668.Params memory) {
        return expectLookup(address(resolver), resolveCall(name_, data));
    }

    function _sign(EIP3668.Params memory lu, bytes memory result) internal view returns (bytes memory) {
        return sign(gateway, address(resolver), lu.callData, result);
    }

    function _unsupported(bytes4 selector) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(IRecordResolver.UnsupportedResolverProfile.selector, selector);
    }

    /// @dev Check the selectors in the documentation.
    function test_errorSelectors() external pure {
        assertEq(LibContext.InvalidContext.selector, bytes4(0x206fb1e7));
        assertEq(LibGateway.ResponseExpired.selector, bytes4(0xbd5e8a47));
        assertEq(LibGateway.InvalidResponseSignature.selector, bytes4(0x15619111));
        assertEq(LibGateway.InvalidResponseResult.selector, bytes4(0xf86195e3));
    }

    ////////////////////////////////////////////////////////////////////////
    // One record
    ////////////////////////////////////////////////////////////////////////

    function test_supportsInterface() external view {
        assertEq(type(IContextResolver).interfaceId, bytes4(0x174adc0c));
        assertTrue(LibIntrospection.supportsInterface(address(resolver), type(IContextResolver).interfaceId));
        assertTrue(LibIntrospection.supportsInterface(address(resolver), type(IAddrResolver).interfaceId));
        assertTrue(LibIntrospection.supportsInterface(address(resolver), type(IAddressResolver).interfaceId));
        assertFalse(LibIntrospection.supportsInterface(address(resolver), type(ITextResolver).interfaceId));
    }

    function test_single_onchain() external {
        resolver.setText(name, "avatar", "onchain");
        assertEq(resolver.resolve(name, avatar), abi.encode("onchain"));
    }

    function test_single_offchain() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        assertEq(lu.urls.length, 1);
        assertEq(lu.urls[0], URL);
        assertEq(lu.callData, resolveCall(name, avatar));
        assertEq(lu.callbackFunction, resolver.resolveCallback.selector);
        expectAnswer(lu, _sign(lu, abi.encode("offchain")), abi.encode("offchain"));
    }

    function test_single_offchain_null() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        expectAnswer(lu, _sign(lu, abi.encode("")), abi.encode(""));
    }

    function test_single_offchain_error() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        bytes memory err = abi.encodeWithSelector(UnreachableName.selector, name);
        expectError(lu, _sign(lu, err), err);
    }

    function test_single_offchain_nestedLookup() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        bytes memory err = abi.encodeWithSelector(
            OffchainLookup.selector, address(resolver), new string[](0), "", resolver.resolveCallback.selector, ""
        );
        expectError(lu, _sign(lu, err), abi.encodeWithSelector(LibGateway.InvalidResponseResult.selector, err));
    }

    function test_single_noContext() external {
        resolver.setText(name, CONTEXT_KEY, "");
        assertEq(resolver.resolve(name, avatar), abi.encode(""));
        vm.expectRevert(_unsupported(UNKNOWN));
        resolver.resolve(name, unknown);
    }

    function test_single_unknownProfile() external {
        EIP3668.Params memory lu = _lookup(name, unknown);
        bytes memory answer = abi.encode(uint256(1), uint256(2));
        expectAnswer(lu, _sign(lu, answer), answer);

        resolver.setOnchainOnly(name, true);
        vm.expectRevert(_unsupported(UNKNOWN));
        resolver.resolve(name, unknown);
    }

    function test_single_invalidCalldata() external {
        vm.expectRevert(bytes(""));
        resolver.resolve(name, abi.encodeWithSelector(ITextResolver.text.selector, bytes32(0)));
    }

    /// @dev The context names the gateway, so the gateway is not asked for it.
    function test_context_neverOffchain() external view {
        bytes memory data = abi.encodeCall(ITextResolver.text, (bytes32(0), CONTEXT_KEY));
        assertEq(resolver.resolve(name, data), abi.encode(makeContext(gateway.addr)));
        assertEq(resolver.resolve(bobName, data), abi.encode(makeContext(gateway.addr))); // inherited
    }

    /// @dev Feature: `text(ccip-context)` is the context in use.
    function test_context_feature() external {
        assertTrue(resolver.supportsFeature(bytes4(keccak256("eth.ens.resolver.ccip-context"))));
        bytes memory data = abi.encodeCall(ITextResolver.text, (bytes32(0), CONTEXT_KEY));
        bytes memory inherited = abi.encode(makeContext(gateway.addr));
        assertEq(resolver.resolve(bobName, data), inherited);
        assertEq(resolver.resolve(wildName, data), inherited);
        assertEq(resolver.resolve(wildName, multicallData(toArray(data))), abi.encode(toArray(inherited)));

        vm.prank(bob);
        _setContext(bobName, otherGateway.addr);
        assertEq(resolver.resolve(bobName, data), abi.encode(makeContext(otherGateway.addr)));
        assertEq(resolver.resolve(wildName, data), inherited);

        resolver.setOnchainOnly(name, true);
        resolver.setText(name, CONTEXT_KEY, "");
        assertEq(resolver.resolve(name, data), abi.encode(""));
        assertEq(resolver.resolve(wildName, data), abi.encode(""));
    }

    /// @dev Always what `resolve()` would use, not what is stored.
    function test_context_sameAsFindContext() external {
        vm.prank(bob);
        _setContext(bobName, otherGateway.addr);
        _expectSameContext(bobName);
        subRegistry.set("bob", bob, address(1), IRegistry(address(0))); // left this resolver
        _expectSameContext(bobName);
        resolver.setOnchainOnly(name, true);
        _expectSameContext(name);
        _expectSameContext(bobName);
        _expectSameContext(wildName);
        ethRegistry.set("raffy", address(this), address(1), subRegistry);
        _expectSameContext(name);
        _expectSameContext(wildName);
    }

    function _expectSameContext(bytes memory name_) internal view {
        (string memory context,) = resolver.findContext(name_);
        bytes memory data = abi.encodeCall(ITextResolver.text, (bytes32(0), CONTEXT_KEY));
        assertEq(resolver.resolve(name_, data), abi.encode(context));
    }

    function test_defaultAddress_beatsOffchain() external {
        bytes memory a = abi.encodePacked(bob);
        bytes memory addr60 = abi.encodeCall(IAddressResolver.addr, (bytes32(0), COIN_TYPE_ETH));
        _lookup(name, addr60);
        resolver.setAddress(name, COIN_TYPE_DEFAULT, a);
        assertEq(resolver.resolve(name, addr60), abi.encode(a));
        _lookup(name, abi.encodeCall(IAddressResolver.addr, (bytes32(0), 0))); // not evm
    }

    /// @dev `hasAddr()` is answered from the same place as `addr()`. The default address is not specific.
    function test_defaultAddress_hasAddr() external {
        bytes memory hasAddr60 = abi.encodeCall(IHasAddressResolver.hasAddr, (bytes32(0), COIN_TYPE_ETH));
        _lookup(name, hasAddr60);
        resolver.setAddress(name, COIN_TYPE_DEFAULT, abi.encodePacked(bob));
        assertEq(resolver.resolve(name, hasAddr60), abi.encode(false));
        resolver.setAddress(name, COIN_TYPE_ETH, abi.encodePacked(bob));
        assertEq(resolver.resolve(name, hasAddr60), abi.encode(true));
        _lookup(name, abi.encodeCall(IHasAddressResolver.hasAddr, (bytes32(0), 0))); // not evm
    }

    function test_manyUrls() external {
        resolver.setText(name, CONTEXT_KEY, string.concat(makeContext(gateway.addr), " https://b.example/{data}"));
        EIP3668.Params memory lu = _lookup(name, avatar);
        assertEq(lu.urls.length, 2);
        assertEq(lu.urls[0], URL);
        assertEq(lu.urls[1], "https://b.example/{data}");
    }

    ////////////////////////////////////////////////////////////////////////
    // Explicit null
    ////////////////////////////////////////////////////////////////////////

    function test_setRecordOnchainOnly() external {
        // cleared is the same as never set
        resolver.setText(name, "avatar", "onchain");
        resolver.setText(name, "avatar", "");
        _lookup(name, avatar);

        vm.expectEmit();
        emit IContextResolver.RecordOnchainOnlyUpdated(
            uint256(NameCoder.namehash(name, 0)), resolver.recordKey(avatar), avatar, true
        );
        resolver.setRecordOnchainOnly(name, avatar, true);
        assertTrue(resolver.isRecordOnchainOnly(name, avatar));
        assertEq(resolver.resolve(name, avatar), abi.encode(""));
        _lookup(name, url); // others are not affected

        // the value still applies
        resolver.setText(name, "avatar", "onchain");
        assertEq(resolver.resolve(name, avatar), abi.encode("onchain"));
        resolver.setText(name, "avatar", "");
        assertEq(resolver.resolve(name, avatar), abi.encode(""));

        resolver.setRecordOnchainOnly(name, avatar, false);
        assertFalse(resolver.isRecordOnchainOnly(name, avatar));
        _lookup(name, avatar);
    }

    /// @dev `addr()`, `addr(60)`, and `hasAddr(60)` are one record.
    function test_setRecordOnchainOnly_addr() external {
        bytes memory addr = abi.encodeCall(IAddrResolver.addr, (bytes32(0)));
        bytes memory addr60 = abi.encodeCall(IAddressResolver.addr, (bytes32(0), COIN_TYPE_ETH));
        bytes memory hasAddr60 = abi.encodeCall(IHasAddressResolver.hasAddr, (bytes32(0), COIN_TYPE_ETH));
        _lookup(name, addr);
        _lookup(name, addr60);
        _lookup(name, hasAddr60);
        resolver.setRecordOnchainOnly(name, addr, true);
        assertEq(resolver.resolve(name, addr), abi.encode(address(0)));
        assertEq(resolver.resolve(name, addr60), abi.encode(""));
        assertEq(resolver.resolve(name, hasAddr60), abi.encode(false));
        _lookup(name, abi.encodeCall(IAddressResolver.addr, (bytes32(0), COIN_TYPE_DEFAULT)));
    }

    function test_setRecordOnchainOnly_ignoresNode(bytes32 node) external {
        resolver.setRecordOnchainOnly(name, abi.encodeCall(ITextResolver.text, (node, "avatar")), true);
        assertEq(resolver.resolve(name, avatar), abi.encode(""));
    }

    function test_setRecordOnchainOnly_unknownProfile() external {
        vm.expectRevert(_unsupported(UNKNOWN));
        resolver.setRecordOnchainOnly(name, unknown, true);
    }

    function test_setRecordOnchainOnly_notAuthorized() external {
        vm.expectRevert(abi.encodeWithSelector(ISharedResolver.CannotModifyName.selector, name));
        vm.prank(bob);
        resolver.setRecordOnchainOnly(name, avatar, true);
    }

    function test_setOnchainOnly() external {
        vm.expectEmit();
        emit IContextResolver.OnchainOnlyUpdated(uint256(NameCoder.namehash(name, 0)), true);
        resolver.setOnchainOnly(name, true);
        assertTrue(resolver.isOnchainOnly(name));
        assertEq(resolver.resolve(name, avatar), abi.encode(""));
        resolver.setOnchainOnly(name, false);
        _lookup(name, avatar);
    }

    /// @dev The owner of the contract can name it, but has no control over names.
    function test_contractOwner() external {
        assertEq(resolver.owner(), namer);
        assertFalse(resolver.canModifyName(name, namer));
        vm.expectRevert(abi.encodeWithSelector(ISharedResolver.CannotModifyName.selector, name));
        vm.prank(namer);
        resolver.setText(name, "avatar", "namer");
    }

    function test_setOnchainOnly_notAuthorized() external {
        vm.expectRevert(abi.encodeWithSelector(ISharedResolver.CannotModifyName.selector, name));
        vm.prank(bob);
        resolver.setOnchainOnly(name, true);
    }

    ////////////////////////////////////////////////////////////////////////
    // Multicall
    ////////////////////////////////////////////////////////////////////////

    function test_multicall_allOnchain() external {
        resolver.setText(name, "avatar", "A");
        resolver.setContenthash(name, hex"1234");
        assertEq(
            resolver.resolve(name, multicallData(toArray(avatar, contenthash))),
            abi.encode(toArray(abi.encode("A"), abi.encode(hex"1234")))
        );
    }

    function test_multicall_mixed() external {
        resolver.setText(name, "url", "onchain");
        EIP3668.Params memory lu = _lookup(name, multicallData(toArray(avatar, url, contenthash)));
        assertEq(lu.callData, resolveCall(name, multicallData(toArray(avatar, contenthash))), "only missing");
        expectAnswer(
            lu,
            _sign(lu, abi.encode(toArray(abi.encode("offchain"), abi.encode(hex"1234")))),
            abi.encode(toArray(abi.encode("offchain"), abi.encode("onchain"), abi.encode(hex"1234")))
        );
    }

    /// @dev Any mix of onchain and offchain records is answered in order.
    function test_multicall_fuzz(uint256 onchain, uint8 n) external {
        n = n % 16;
        bytes[] memory calls = new bytes[](n);
        bytes[] memory answers = new bytes[](n);
        bytes[] memory asked = new bytes[](n);
        bytes[] memory offchain = new bytes[](n);
        uint256 missing;
        for (uint256 i; i < n; ++i) {
            string memory key = vm.toString(i);
            calls[i] = abi.encodeCall(ITextResolver.text, (bytes32(0), key));
            answers[i] = abi.encode(string.concat("value", key));
            if ((onchain >> i) & 1 == 1) {
                resolver.setText(name, key, string.concat("value", key));
            } else {
                asked[missing] = calls[i];
                offchain[missing++] = answers[i];
            }
        }
        assembly {
            mstore(asked, missing)
            mstore(offchain, missing)
        }
        if (missing == 0) {
            assertEq(resolver.resolve(name, multicallData(calls)), abi.encode(answers));
        } else {
            EIP3668.Params memory lu = _lookup(name, multicallData(calls));
            assertEq(lu.callData, resolveCall(name, multicallData(asked)));
            expectAnswer(lu, _sign(lu, abi.encode(offchain)), abi.encode(answers));
        }
    }

    function test_multicall_explicitNull() external {
        resolver.setRecordOnchainOnly(name, avatar, true);
        EIP3668.Params memory lu = _lookup(name, multicallData(toArray(avatar, url)));
        assertEq(lu.callData, resolveCall(name, multicallData(toArray(url))));
        expectAnswer(
            lu, _sign(lu, abi.encode(toArray(abi.encode("U")))), abi.encode(toArray(abi.encode(""), abi.encode("U")))
        );
    }

    /// @dev Onchain records survive a gateway that doesn't know the name.
    function test_multicall_gatewayError() external {
        resolver.setText(name, "url", "onchain");
        EIP3668.Params memory lu = _lookup(name, multicallData(toArray(avatar, url)));
        bytes memory err = abi.encodeWithSelector(UnreachableName.selector, name);
        expectAnswer(lu, _sign(lu, err), abi.encode(toArray(err, abi.encode("onchain"))));
    }

    function test_multicall_wrongCount() external view {
        EIP3668.Params memory lu = _lookup(name, multicallData(toArray(avatar, url)));
        bytes memory result = abi.encode(toArray(abi.encode("A")));
        expectError(lu, _sign(lu, result), abi.encodeWithSelector(LibGateway.InvalidResponseResult.selector, result));
    }

    /// @dev Bad calls are answered with their error, and don't affect the rest.
    function test_multicall_badCalls() external {
        resolver.setText(name, "url", "onchain");
        assertEq(
            resolver.resolve(
                name,
                multicallData(
                    toArray(
                        multicallData(toArray(url)), // recursive
                        abi.encodeWithSelector(IAddressResolver.addr.selector, bytes32(0)), // too short
                        url
                    )
                )
            ),
            abi.encode(toArray(_unsupported(IMulticallable.multicall.selector), "", abi.encode("onchain")))
        );
    }

    /// @dev With too little gas, it has to fail: a record that ran out of gas is not a missing record.
    function test_multicall_lowGas_onchain() external {
        resolver.setText(name, "avatar", string(new bytes(5000)));
        resolver.setText(name, "url", "onchain");
        _sweepGas(resolveCall(name, multicallData(toArray(url, avatar))));
    }

    function test_multicall_lowGas_offchain() external {
        resolver.setText(name, "avatar", string(new bytes(5000)));
        bytes memory data = multicallData(toArray(url, avatar));
        _sweepGas(resolveCall(name, data));

        EIP3668.Params memory lu = _lookup(name, data);
        bytes memory response = _sign(lu, abi.encode(toArray(abi.encode("offchain"))));
        _sweepGas(abi.encodeWithSelector(lu.callbackFunction, response, lu.extraData));
    }

    function test_context_lowGas() external view {
        bytes memory data = abi.encodeCall(ITextResolver.text, (bytes32(0), CONTEXT_KEY));
        _sweepGas(resolveCall(wildName, data));
        _sweepGas(resolveCall(wildName, multicallData(toArray(data, data))));
    }

    /// @dev Expect that `call` has the same result with any amount of gas, unless it runs out.
    function _sweepGas(bytes memory call) internal view {
        uint256 enough = gasleft();
        (bool ok, bytes memory v) = address(resolver).staticcall(call);
        enough = 2 * (enough - gasleft());
        bytes32 expected = keccak256(abi.encode(ok, v));
        uint256 same;
        for (uint256 gas_ = enough / 50; gas_ < enough; gas_ += enough / 500) {
            uint256 ptr;
            assembly {
                ptr := mload(64)
            }
            (ok, v) = address(resolver).staticcall{gas: gas_}(call);
            if (ok || v.length > 0) {
                assertEq(keccak256(abi.encode(ok, v)), expected, vm.toString(gas_));
                ++same;
            }
            assembly {
                mstore(64, ptr) // reuse the memory
            }
        }
        assertGt(same, 0);
    }

    function test_multicall_noContext() external {
        resolver.setText(name, CONTEXT_KEY, "");
        assertEq(
            resolver.resolve(name, multicallData(toArray(avatar, unknown))),
            abi.encode(toArray(abi.encode(""), _unsupported(UNKNOWN)))
        );
    }

    ////////////////////////////////////////////////////////////////////////
    // Finding the context
    ////////////////////////////////////////////////////////////////////////

    function _expectContext(bytes memory name_, address signer, uint256 offset) internal view {
        (string memory context, uint256 found) = resolver.findContext(name_);
        assertEq(context, signer == address(0) ? "" : makeContext(signer), "context");
        assertEq(found, offset, "offset");
    }

    function test_findContext_inherited() external view {
        _expectContext(name, gateway.addr, 0);
        _expectContext(bobName, gateway.addr, 4);
        _expectContext(wildName, gateway.addr, 4);
        _expectContext(NameCoder.encode("eth"), address(0), 0);
        _expectContext(NameCoder.encode("other.eth"), address(0), 0);
        _expectContext(hex"00", address(0), 0);

        EIP3668.Params memory lu = _lookup(wildName, avatar);
        expectAnswer(lu, _sign(lu, abi.encode("wild")), abi.encode("wild"));
    }

    function test_findContext_nearest() external {
        vm.prank(bob);
        _setContext(bobName, otherGateway.addr);
        _expectContext(bobName, otherGateway.addr, 0);
        _expectContext(name, gateway.addr, 0);

        // names that aren't registered are set by the owner above
        _setContext(NameCoder.encode("b.raffy.eth"), otherGateway.addr);
        _expectContext(wildName, otherGateway.addr, 2);
        _expectContext(NameCoder.encode("c.raffy.eth"), gateway.addr, 2);
    }

    /// @dev The old context of a name that moved to another resolver is not used by names below it.
    function test_findContext_ancestorUsesOtherResolver() external {
        ethRegistry.set("raffy", address(this), address(1), subRegistry);
        _expectContext(bobName, address(0), 0);
        _expectContext(name, address(0), 0);
        assertEq(resolver.resolve(bobName, avatar), abi.encode(""));
    }

    function test_findContext_skipsOtherResolver() external {
        MockRegistry deepRegistry = new MockRegistry();
        subRegistry.set("b", address(this), address(1), deepRegistry);
        deepRegistry.set("a", address(this), address(resolver), IRegistry(address(0)));
        _setContext(NameCoder.encode("b.raffy.eth"), otherGateway.addr);
        _expectContext(wildName, gateway.addr, 4);
    }

    /// @dev bob opts out for his name and everything below it.
    function test_findContext_onchainOnly_blocksInherited() external {
        bytes memory below = NameCoder.encode("x.bob.raffy.eth");
        _expectContext(below, gateway.addr, 6);
        vm.prank(bob);
        resolver.setOnchainOnly(bobName, true);
        _expectContext(bobName, address(0), 0);
        _expectContext(below, address(0), 0);
        assertEq(resolver.resolve(bobName, avatar), abi.encode(""));
        assertEq(resolver.resolve(below, avatar), abi.encode(""));
    }

    /// @dev A name can be onchain-only and still have a gateway for the names below it.
    function test_findContext_onchainOnly_ownContext() external {
        resolver.setOnchainOnly(name, true);
        assertEq(resolver.resolve(name, avatar), abi.encode(""));
        _expectContext(bobName, gateway.addr, 4);
        _lookup(bobName, avatar);
    }

    function test_clear_removesContextAndSettings() external {
        resolver.setOnchainOnly(name, true);
        resolver.setRecordOnchainOnly(name, avatar, true);
        resolver.clear(name);
        assertFalse(resolver.isOnchainOnly(name));
        assertFalse(resolver.isRecordOnchainOnly(name, avatar));
        _expectContext(name, address(0), 0);
    }

    function test_setText_invalidContext() external {
        vm.expectRevert(abi.encodeWithSelector(LibContext.InvalidContext.selector, "https://gateway.example/"));
        resolver.setText(name, CONTEXT_KEY, "https://gateway.example/");
        resolver.setText(name, "ccip-contexts", "https://gateway.example/"); // other keys are not checked
    }

    /// @dev A registry can't make this contract revert an `OffchainLookup` of its choice.
    function test_hostileRegistry() external {
        bytes memory err = abi.encodeWithSelector(
            OffchainLookup.selector, address(resolver), new string[](0), "", resolver.resolveCallback.selector, ""
        );
        IRegistry hostile = IRegistry(address(new MockFixed(err, true)));
        ethRegistry.set("raffy", address(this), address(resolver), hostile);
        vm.expectRevert(abi.encodeWithSelector(LibResolution.ResolutionError.selector, hostile, err));
        resolver.resolve(bobName, avatar);
    }

    ////////////////////////////////////////////////////////////////////////
    // Callback
    ////////////////////////////////////////////////////////////////////////

    function _invalidSignature(address signer) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(LibGateway.InvalidResponseSignature.selector, abi.encodePacked(signer));
    }

    function test_callback_wrongSigner() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        expectError(
            lu, sign(otherGateway, address(resolver), lu.callData, abi.encode("evil")), _invalidSignature(gateway.addr)
        );
    }

    function test_callback_wrongResolver() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        expectError(lu, sign(gateway, address(1), lu.callData, abi.encode("A")), _invalidSignature(gateway.addr));
    }

    function test_callback_wrongRequest() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        expectError(
            lu,
            sign(gateway, address(resolver), resolveCall(name, url), abi.encode("U")),
            _invalidSignature(gateway.addr)
        );
    }

    function test_callback_modifiedResult() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        (, uint64 expires, bytes memory signature) = abi.decode(_sign(lu, abi.encode("A")), (bytes, uint64, bytes));
        expectError(lu, abi.encode(abi.encode("B"), expires, signature), _invalidSignature(gateway.addr));
    }

    function test_callback_expires() external {
        EIP3668.Params memory lu = _lookup(name, avatar);
        uint64 expires = uint64(block.timestamp + 60);
        bytes memory response = sign(gateway, address(resolver), lu.callData, abi.encode("A"), expires);
        vm.warp(expires);
        expectAnswer(lu, response, abi.encode("A"));
        vm.warp(expires + 1);
        expectError(lu, response, abi.encodeWithSelector(LibGateway.ResponseExpired.selector, expires));
    }

    /// @dev Replacing the signer applies immediately.
    function test_callback_rotatedSigner() external {
        EIP3668.Params memory lu = _lookup(name, avatar);
        bytes memory response = _sign(lu, abi.encode("A"));
        _setContext(name, otherGateway.addr);
        expectError(lu, response, _invalidSignature(otherGateway.addr));
    }

    /// @dev `extraData` can't choose the signer: only the question.
    function test_callback_forgedExtraData() external {
        vm.prank(bob);
        _setContext(bobName, otherGateway.addr);
        EIP3668.Params memory lu = _lookup(bobName, avatar);
        lu.extraData = abi.encode(name, avatar);
        lu.callData = resolveCall(name, avatar);
        expectError(
            lu, sign(otherGateway, address(resolver), lu.callData, abi.encode("evil")), _invalidSignature(gateway.addr)
        );
    }

    function test_callback_setMeanwhile() external {
        EIP3668.Params memory one = _lookup(name, avatar);
        EIP3668.Params memory two = _lookup(name, multicallData(toArray(avatar, url)));
        bytes memory response = _sign(two, abi.encode(toArray(abi.encode("A"), abi.encode("U"))));
        resolver.setText(name, "avatar", "onchain");
        expectAnswer(one, _sign(one, abi.encode("A")), abi.encode("onchain"));
        expectError(two, response, _invalidSignature(gateway.addr)); // not the same request
    }

    ////////////////////////////////////////////////////////////////////////
    // Legacy
    ////////////////////////////////////////////////////////////////////////

    function test_legacy_addr() external {
        bytes32 node = NameCoder.namehash(name, 0);
        assertEq(resolver.addr(node), address(0));
        assertEq(resolver.addr(node, COIN_TYPE_ETH), "");
        resolver.setAddress(name, COIN_TYPE_DEFAULT, abi.encodePacked(bob));
        assertEq(resolver.addr(node), bob);
        assertEq(resolver.addr(node, COIN_TYPE_ETH), abi.encodePacked(bob));
        resolver.setAddress(name, COIN_TYPE_ETH, abi.encodePacked(this));
        resolver.setAddress(name, 0, hex"1234");
        assertEq(resolver.addr(node), address(this));
        assertEq(resolver.addr(node, COIN_TYPE_ETH), abi.encodePacked(this));
        assertEq(resolver.addr(node, 0), hex"1234");
    }

    function test_resolveOnchain() external {
        (bytes memory v, bool isFinal) = resolver.resolveOnchain(name, avatar);
        assertEq(v, abi.encode(""));
        assertFalse(isFinal);
        resolver.setText(name, "avatar", "A");
        (v, isFinal) = resolver.resolveOnchain(name, avatar);
        assertEq(v, abi.encode("A"));
        assertTrue(isFinal);
        (, isFinal) = resolver.resolveOnchain(name, abi.encodeCall(INameResolver.name, (bytes32(0))));
        assertFalse(isFinal);
    }
}
