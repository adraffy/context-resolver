// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";

import {ContextDNSResolver} from "../src/ContextDNSResolver.sol";
import {ContextResolver} from "../src/ContextResolver.sol";
import {ENSV2} from "ens-std/ENS.sol";
import {IRegistry} from "ens-std/IRegistry.sol";

/// @notice Deploys both resolvers with CREATE2.
///
///         With the same owner, `ContextDNSResolver` gets the same address on every chain.
///         `ContextResolver` doesn't: its address also depends on the root registry, which is different on each chain.
///
/// @dev Without `--broadcast`, this is only a simulation:
///
///          OWNER=<address> forge script script/Deploy.s.sol --rpc-url <url>
///
contract Deploy is Script {
    error NoRootRegistry(uint256 chainId);

    /// @dev `OWNER` is required. `ROOT_REGISTRY` is the ENSv2 root registry of the chain by default.
    function run() external returns (ContextResolver, ContextDNSResolver) {
        return deploy(IRegistry(vm.envOr("ROOT_REGISTRY", address(ENSV2()))), vm.envAddress("OWNER"));
    }

    /// @param root The ENSv2 root registry.
    /// @param owner The account that can name the contracts.
    function deploy(IRegistry root, address owner)
        public
        returns (ContextResolver resolver, ContextDNSResolver dnsResolver)
    {
        if (address(root).code.length == 0) revert NoRootRegistry(block.chainid);
        vm.startBroadcast();
        resolver = new ContextResolver{salt: 0}(root, owner);
        dnsResolver = new ContextDNSResolver{salt: 0}(owner);
        vm.stopBroadcast();
    }
}
