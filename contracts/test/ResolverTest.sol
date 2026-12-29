// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

import {Test, Vm} from "forge-std/Test.sol";

import {LibGateway, OffchainLookup} from "../src/libraries/LibGateway.sol";
import {IExtendedResolver, IMulticallable} from "../src/vendor/ens-std/IResolverProfiles.sol";

/// @dev Helpers to play the client and the gateway.
abstract contract ResolverTest is Test {
    struct Lookup {
        address sender;
        string[] urls;
        bytes request;
        bytes4 callback;
        bytes extraData;
    }

    string constant URL = "https://gateway.example/";

    Vm.Wallet gateway = vm.createWallet("gateway");
    Vm.Wallet otherGateway = vm.createWallet("otherGateway");

    /// @dev Format `<signer> <url>`.
    function makeContext(bytes memory signer, string memory url) internal pure returns (string memory) {
        return string.concat(vm.toString(signer), " ", url);
    }

    function makeContext(address signer) internal pure returns (string memory) {
        return makeContext(abi.encodePacked(signer), URL);
    }

    /// @dev Call and expect `OffchainLookup`.
    function expectLookup(address target, bytes memory call) internal view returns (Lookup memory lu) {
        (bool ok, bytes memory v) = target.staticcall(call);
        assertFalse(ok, "expected revert");
        assertEq(bytes4(v), OffchainLookup.selector, "expected OffchainLookup");
        (lu.sender, lu.urls, lu.request, lu.callback, lu.extraData) =
            abi.decode(_skip4(v), (address, string[], bytes, bytes4, bytes));
        assertEq(lu.sender, target, "sender");
    }

    /// @dev Call the callback like a client would.
    function finish(Lookup memory lu, bytes memory response) internal view returns (bool ok, bytes memory v) {
        (ok, v) = lu.sender.staticcall(abi.encodeWithSelector(lu.callback, response, lu.extraData));
        if (ok) v = abi.decode(v, (bytes));
    }

    function expectAnswer(Lookup memory lu, bytes memory response, bytes memory answer) internal view {
        (bool ok, bytes memory v) = finish(lu, response);
        assertTrue(ok, vm.toString(v));
        assertEq(v, answer, "answer");
    }

    function expectError(Lookup memory lu, bytes memory response, bytes memory err) internal view {
        (bool ok, bytes memory v) = finish(lu, response);
        assertFalse(ok, "expected revert");
        assertEq(v, err, "error");
    }

    /// @dev Sign like an "ens" gateway.
    function sign(Vm.Wallet memory wallet, address resolver, bytes memory request, bytes memory result)
        internal
        view
        returns (bytes memory)
    {
        return sign(wallet, resolver, request, result, uint64(block.timestamp + 60));
    }

    function sign(Vm.Wallet memory wallet, address resolver, bytes memory request, bytes memory result, uint64 expires)
        internal
        pure
        returns (bytes memory)
    {
        bytes32 hash = LibGateway.responseHash(resolver, expires, request, result);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(wallet.privateKey, hash);
        return abi.encode(result, expires, abi.encodePacked(r, s, v));
    }

    function resolveCall(bytes memory name, bytes memory data) internal pure returns (bytes memory) {
        return abi.encodeCall(IExtendedResolver.resolve, (name, data));
    }

    function multicallData(bytes[] memory calls) internal pure returns (bytes memory) {
        return abi.encodeCall(IMulticallable.multicall, (calls));
    }

    function toArray(bytes memory a) internal pure returns (bytes[] memory v) {
        v = new bytes[](1);
        v[0] = a;
    }

    function toArray(bytes memory a, bytes memory b) internal pure returns (bytes[] memory v) {
        v = new bytes[](2);
        (v[0], v[1]) = (a, b);
    }

    function toArray(bytes memory a, bytes memory b, bytes memory c) internal pure returns (bytes[] memory v) {
        v = new bytes[](3);
        (v[0], v[1], v[2]) = (a, b, c);
    }

    function _skip4(bytes memory v) private pure returns (bytes memory ret) {
        ret = new bytes(v.length - 4);
        assembly {
            mcopy(add(ret, 32), add(v, 36), mload(ret))
        }
    }
}
