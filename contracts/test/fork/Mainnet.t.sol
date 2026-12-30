// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ContextDNSResolver} from "../../src/ContextDNSResolver.sol";
import {ContextResolver} from "../../src/ContextResolver.sol";
import {LibContext} from "../../src/libraries/LibContext.sol";
import {LibGateway} from "../../src/libraries/LibGateway.sol";
import {Ownable} from "../../src/vendor/openzeppelin/Ownable.sol";
import {EIP3668} from "ens-std/EIP3668.sol";
import {ENSV2_MAINNET, UNIVERSAL_RESOLVER} from "ens-std/ENS.sol";
import {COIN_TYPE_ETH} from "ens-std/ENSIP19.sol";
import {Grant} from "ens-std/IEnhancedAccessControl.sol";
import {ISharedResolver} from "ens-std/IRecordResolver.sol";
import {IOwnedRegistry, IPermissionedRegistry, IRegistry, RegistryRolesLib} from "ens-std/IRegistry.sol";
import {IAddressResolver, ITextResolver} from "ens-std/IResolverProfiles.sol";
import {IUniversalResolver} from "ens-std/IUniversalResolver.sol";
import {NameCoder} from "ens-std/NameCoder.sol";
import {ResolverTest} from "../ResolverTest.sol";

interface IVerifiableFactory {
    function deployProxy(address implementation, uint256 salt, bytes memory data) external returns (address);
}

interface IUserRegistry {
    function initialize(Grant[] calldata grants) external;
}

interface IBatchGateway {
    struct Request {
        address sender;
        string[] urls;
        bytes data;
    }

    function query(Request[] calldata requests) external view returns (bool[] memory failures, bytes[] memory responses);
}

interface IDNSTLDResolver {
    function DNSSEC_ORACLE() external view returns (address);
    function getResolver(bytes calldata name) external view returns (address, bool);
}

interface IReverseRegistrar {
    function defaultResolver() external view returns (address);
    function setNameForAddr(address addr, address owner, address resolver, string memory name)
        external
        returns (bytes32);
}

interface IDefaultReverseRegistrarAdapter {
    function setName(address account, string calldata name) external;
}

/// @dev The resolvers with the ENSv2 contracts on mainnet, instead of mocks.
///
///          FOUNDRY_PROFILE=fork forge test
///
///      Uses `MAINNET_RPC_URL` if set. It must be an archive node, since the block is pinned.
contract MainnetForkTest is ResolverTest {
    uint256 constant BLOCK = 26737000;

    address constant ETH_REGISTRAR = 0xD6D8369e55c94Ae8AFA714E6cF7AB5bE54D5CC81;
    IVerifiableFactory constant FACTORY = IVerifiableFactory(0x77510ba162dfeA3d8989E3f0928a691B345730D2);
    address constant USER_REGISTRY_IMPL = 0xFAA23592ACA10A6d8875b18eA86954e8EB6d8d72;

    IReverseRegistrar constant REVERSE_REGISTRAR = IReverseRegistrar(0xa58E81fe9b61B5c3fE2AFD33CF304c454AbFc7Cb);
    IDefaultReverseRegistrarAdapter constant DEFAULT_REVERSE_REGISTRAR_ADAPTER =
        IDefaultReverseRegistrarAdapter(0xd86E32499eCAFe9c181dd7410f93A1a9bB61ef0d);

    uint256 constant COIN_TYPE_BASE = 0x80002105;
    uint256 constant TOKEN_ROLES = RegistryRolesLib.ROLE_SET_SUBREGISTRY | RegistryRolesLib.ROLE_SET_SUBREGISTRY_ADMIN
        | RegistryRolesLib.ROLE_SET_RESOLVER | RegistryRolesLib.ROLE_SET_RESOLVER_ADMIN
        | RegistryRolesLib.ROLE_CAN_TRANSFER_ADMIN;

    address alice = makeAddr("context-resolver:alice");
    address bob = makeAddr("context-resolver:bob");
    address namer = makeAddr("context-resolver:namer"); // owns the contracts

    string constant LABEL = "context-resolver-test";
    string constant NAME = "context-resolver-test.eth";
    bytes name = NameCoder.encode(NAME); // alice
    bytes bobName = NameCoder.encode("bob.context-resolver-test.eth"); // bob
    bytes wildName = NameCoder.encode("a.b.context-resolver-test.eth"); // not registered

    bytes avatar = abi.encodeCall(ITextResolver.text, (bytes32(0), "avatar"));
    bytes url = abi.encodeCall(ITextResolver.text, (bytes32(0), "url"));
    bytes addrBase = abi.encodeCall(IAddressResolver.addr, (bytes32(0), COIN_TYPE_BASE));

    ContextResolver resolver;
    ContextDNSResolver dnsResolver;
    IPermissionedRegistry ethRegistry;
    IPermissionedRegistry subRegistry;
    uint256 tokenId;
    uint64 expiry;

    function setUp() external {
        vm.createSelectFork(vm.envOr("MAINNET_RPC_URL", string("https://mainnet.gateway.tenderly.co")), BLOCK);
        resolver = new ContextResolver(ENSV2_MAINNET, namer);
        dnsResolver = new ContextDNSResolver(namer);

        Grant[] memory grants = new Grant[](1);
        grants[0] = Grant({account: alice, roleBitmap: RegistryRolesLib.ROLE_REGISTRAR});
        subRegistry = IPermissionedRegistry(
            FACTORY.deployProxy(USER_REGISTRY_IMPL, 0, abi.encodeCall(IUserRegistry.initialize, (grants)))
        );

        ethRegistry = IPermissionedRegistry(address(ENSV2_MAINNET.getSubregistry("eth")));
        expiry = uint64(block.timestamp + 365 days);
        vm.prank(ETH_REGISTRAR);
        tokenId = ethRegistry.register(LABEL, alice, subRegistry, address(resolver), TOKEN_ROLES, expiry);
        vm.prank(alice);
        subRegistry.register("bob", bob, IRegistry(address(0)), address(resolver), TOKEN_ROLES, expiry);
        vm.prank(alice);
        resolver.setText(name, "ccip-context", makeContext(gateway.addr));
    }

    /// @dev Resolve like a client does, and expect a lookup.
    function _lookup(bytes memory name_, bytes memory data) internal view returns (EIP3668.Params memory) {
        return expectLookup(address(UNIVERSAL_RESOLVER), resolveCall(name_, data));
    }

    /// @dev Resolve like a client does, and expect an answer from the gateway.
    function _expectOffchain(bytes memory name_, bytes memory data, bytes memory answer) internal view {
        EIP3668.Params memory lu = _lookup(name_, data);
        assertEq(lu.urls[0], URL);
        assertEq(lu.callData, resolveCall(name_, data));
        expectAnswer(lu, sign(gateway, address(resolver), lu.callData, answer), answer);
    }

    function _expectOnchain(bytes memory name_, bytes memory data, bytes memory answer) internal view {
        (bytes memory v, address r) = UNIVERSAL_RESOLVER.resolve(name_, data);
        assertEq(v, answer);
        assertEq(r, address(resolver));
    }

    ////////////////////////////////////////////////////////////////////////
    // Resolution
    ////////////////////////////////////////////////////////////////////////

    function test_onchain() external {
        vm.prank(alice);
        resolver.setText(name, "avatar", "onchain");
        _expectOnchain(name, avatar, abi.encode("onchain"));
    }

    function test_offchain() external view {
        _expectOffchain(name, avatar, abi.encode("offchain"));
    }

    /// @dev The context in use can be read like any other record.
    function test_context() external {
        bytes memory data = abi.encodeCall(ITextResolver.text, (bytes32(0), "ccip-context"));
        _expectOnchain(name, data, abi.encode(makeContext(gateway.addr)));
        _expectOnchain(wildName, data, abi.encode(makeContext(gateway.addr)));
        vm.prank(alice);
        resolver.setText(name, "ccip-context", "");
        _expectOnchain(wildName, data, abi.encode(""));
    }

    function test_offchain_wildcard() external view {
        _expectOffchain(wildName, avatar, abi.encode("offchain"));
    }

    /// @dev At this block, the UniversalResolver resolves each record of a multicall separately with a batch gateway:
    ///      it calls `supportsFeature()` with dirty bits, which reverts (fixed in ensdomains/ens-contracts#588).
    ///      Clients like viem answer that batch themselves, so the gateway gets the same requests as below.
    function test_multicall() external {
        vm.prank(alice);
        resolver.setText(name, "avatar", "onchain");
        EIP3668.Params memory lu = _lookup(name, multicallData(toArray(avatar, url)));

        assertEq(bytes4(lu.callData), IBatchGateway.query.selector);
        IBatchGateway.Request[] memory requests = abi.decode(skip4(lu.callData), (IBatchGateway.Request[]));
        assertEq(requests.length, 1); // only what is missing
        assertEq(requests[0].sender, address(resolver));
        assertEq(requests[0].urls[0], URL);
        assertEq(requests[0].data, resolveCall(name, url));

        bytes memory response = sign(gateway, address(resolver), requests[0].data, abi.encode("offchain"));
        expectAnswer(
            lu,
            abi.encode(new bool[](1), toArray(response)),
            abi.encode(toArray(abi.encode("onchain"), abi.encode("offchain")))
        );
    }

    function test_explicitNull() external {
        vm.prank(alice);
        resolver.setRecordOnchainOnly(name, avatar, true);
        _expectOnchain(name, avatar, abi.encode(""));
        _expectOffchain(name, url, abi.encode("offchain"));
    }

    /// @dev The sender is the UniversalResolver, but it's not who verifies the response.
    function test_signedForSender() external view {
        EIP3668.Params memory lu = _lookup(name, avatar);
        assertEq(lu.sender, address(UNIVERSAL_RESOLVER));
        expectError(
            lu,
            sign(gateway, lu.sender, lu.callData, abi.encode("offchain")),
            abi.encodeWithSelector(
                IUniversalResolver.ResolverError.selector,
                abi.encodeWithSelector(LibGateway.InvalidResponseSignature.selector, abi.encodePacked(gateway.addr))
            )
        );
    }

    ////////////////////////////////////////////////////////////////////////
    // Ownership
    ////////////////////////////////////////////////////////////////////////

    function test_owner() external {
        assertEq(resolver.ownerOf(name), alice);
        assertEq(resolver.ownerOf(bobName), bob);
        assertEq(resolver.ownerOf(wildName), alice); // nearest
        vm.expectRevert(abi.encodeWithSelector(ISharedResolver.CannotModifyName.selector, bobName));
        vm.prank(alice);
        resolver.setText(bobName, "avatar", "alice");
    }

    function test_subname_inheritsContext() external {
        _expectOffchain(bobName, avatar, abi.encode("offchain"));
        vm.prank(bob);
        resolver.setOnchainOnly(bobName, true);
        _expectOnchain(bobName, avatar, abi.encode(""));
    }

    /// @dev Existing records stay after a transfer, until the new owner clears them.
    function test_transfer() external {
        vm.prank(alice);
        ethRegistry.safeTransferFrom(alice, bob, tokenId, 1, "");
        assertEq(resolver.ownerOf(name), bob);
        _expectOffchain(name, addrBase, abi.encode(abi.encodePacked(alice)));

        vm.expectRevert(abi.encodeWithSelector(ISharedResolver.CannotModifyName.selector, name));
        vm.prank(alice);
        resolver.setText(name, "avatar", "alice");

        vm.prank(bob);
        resolver.clear(name);
        _expectOnchain(name, addrBase, abi.encode(""));
    }

    function test_expired() external {
        vm.warp(expiry);
        (string memory context,) = resolver.findContext(name);
        assertEq(context, ""); // it doesn't use this resolver anymore
        assertEq(resolver.ownerOf(name), IOwnedRegistry(address(ENSV2_MAINNET)).findOwner("eth")); // nearest
        vm.expectRevert(abi.encodeWithSelector(ISharedResolver.CannotModifyName.selector, name));
        vm.prank(alice);
        resolver.setText(name, "avatar", "alice");
    }

    /// @dev A name that is still in ENSv1 can't be used by its ENSv1 owner.
    function test_notMigrated() external view {
        bytes memory v = NameCoder.encode("vitalik.eth");
        assertEq(ethRegistry.findOwner("vitalik"), address(0));
        assertEq(resolver.ownerOf(v), IOwnedRegistry(address(ENSV2_MAINNET)).findOwner("eth"));
        (string memory context,) = resolver.findContext(v);
        assertEq(context, "");
    }

    ////////////////////////////////////////////////////////////////////////
    // Primary Name
    ////////////////////////////////////////////////////////////////////////

    /// @dev Named by the ENSv1 registrar, which only knows `owner()`.
    function test_primaryName() external {
        address publicResolver = REVERSE_REGISTRAR.defaultResolver();
        address[2] memory accounts = [address(resolver), address(dnsResolver)];
        for (uint256 i; i < accounts.length; ++i) {
            vm.expectRevert();
            vm.prank(alice);
            REVERSE_REGISTRAR.setNameForAddr(accounts[i], alice, publicResolver, NAME);

            vm.prank(namer);
            REVERSE_REGISTRAR.setNameForAddr(accounts[i], namer, publicResolver, NAME);
            _expectPrimaryName(accounts[i]);
        }
    }

    /// @dev Named for every EVM chain, by the ENSv2 adapter.
    function test_primaryName_default() external {
        address[2] memory accounts = [address(resolver), address(dnsResolver)];
        for (uint256 i; i < accounts.length; ++i) {
            vm.expectRevert(abi.encodeWithSignature("UnauthorizedNamer(address)", alice));
            vm.prank(alice);
            DEFAULT_REVERSE_REGISTRAR_ADAPTER.setName(accounts[i], NAME);

            vm.prank(namer);
            DEFAULT_REVERSE_REGISTRAR_ADAPTER.setName(accounts[i], NAME);
            _expectPrimaryName(accounts[i]);
        }
    }

    /// @dev The name has to resolve to the account too. It stays after the contract has no owner.
    function _expectPrimaryName(address account) internal {
        vm.prank(alice);
        resolver.setAddress(name, COIN_TYPE_ETH, abi.encodePacked(account));
        vm.prank(namer);
        Ownable(account).renounceOwnership();
        (string memory primary, address r,) = UNIVERSAL_RESOLVER.reverse(abi.encodePacked(account), COIN_TYPE_ETH);
        assertEq(primary, NAME);
        assertEq(r, address(resolver));
    }

    ////////////////////////////////////////////////////////////////////////
    // DNS
    ////////////////////////////////////////////////////////////////////////

    /// @dev UniversalResolver => DNSTLDResolver => ContextDNSResolver. Only the DNSSEC proof is a mock.
    function test_dns() external {
        bytes memory dnsName = _mockDNS();
        EIP3668.Params memory lu = _lookup(dnsName, avatar); // TXT record
        bytes memory proof = abi.encode(new bytes[](0));
        lu = expectLookup(lu.sender, abi.encodeWithSelector(lu.callbackFunction, proof, lu.extraData));
        assertEq(lu.urls[0], URL);
        assertEq(lu.callData, resolveCall(dnsName, avatar));
        bytes memory answer = abi.encode("offchain");
        expectAnswer(lu, sign(gateway, address(dnsResolver), lu.callData, answer), answer);
    }

    /// @dev Like a tool: find the resolver of a DNS name, check the feature, and read the context.
    ///      Only the TXT record is offchain.
    function test_dns_context() external {
        bytes memory dnsName = _mockDNS();
        bytes memory proof = abi.encode(new bytes[](0));
        (address found,,) = UNIVERSAL_RESOLVER.findResolver(dnsName);

        EIP3668.Params memory lu = expectLookup(found, abi.encodeCall(IDNSTLDResolver.getResolver, (dnsName)));
        (bool ok, bytes memory v) = found.staticcall(abi.encodeWithSelector(lu.callbackFunction, proof, lu.extraData));
        assertTrue(ok);
        (address underlying,) = abi.decode(v, (address, bool));
        assertEq(underlying, address(dnsResolver));
        assertTrue(ContextDNSResolver(underlying).supportsFeature(LibContext.FEATURE));

        lu = _lookup(dnsName, abi.encodeCall(ITextResolver.text, (bytes32(0), "ccip-context")));
        expectAnswer(lu, proof, abi.encode(makeContext(gateway.addr)));
    }

    /// @dev Mock the DNSSEC proof of a TXT record with a context.
    function _mockDNS() internal returns (bytes memory dnsName) {
        dnsName = NameCoder.encode("context-resolver-test.xyz");
        bytes memory txt =
            bytes(string.concat("ENS1 ", vm.toString(address(dnsResolver)), " ", makeContext(gateway.addr)));
        bytes memory rdata = _txtChunks(txt, 100); // more than one string
        address oracle = IDNSTLDResolver(ENSV2_MAINNET.getResolver("xyz")).DNSSEC_ORACLE();
        vm.mockCall(
            oracle,
            abi.encodeWithSignature("verifyRRSet((bytes,bytes)[])"),
            abi.encode(
                abi.encodePacked(dnsName, uint16(16), uint16(1), uint32(300), uint16(rdata.length), rdata),
                uint32(block.timestamp)
            )
        );
    }

    /// @dev Encode a TXT record as strings of up to `size` bytes.
    function _txtChunks(bytes memory txt, uint256 size) internal pure returns (bytes memory rdata) {
        for (uint256 i; i < txt.length; i += size) {
            uint256 n = txt.length - i < size ? txt.length - i : size;
            bytes memory chunk = new bytes(n);
            for (uint256 j; j < n; ++j) {
                chunk[j] = txt[i + j];
            }
            rdata = abi.encodePacked(rdata, uint8(n), chunk);
        }
    }
}
