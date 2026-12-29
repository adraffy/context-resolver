// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script} from "forge-std/Script.sol";

import {ContextDNSResolver} from "../src/ContextDNSResolver.sol";
import {ContextResolver} from "../src/ContextResolver.sol";
import {ENSV2} from "ens-std/ENS.sol";
import {IRegistry} from "ens-std/IRegistry.sol";

/// @notice Deploys both resolvers with CREATE2.
///
///         `ContextDNSResolver` gets the same address on every chain. `ContextResolver` doesn't:
///         its address depends on the root registry, which is different on each chain.
///
/// @dev Without `--broadcast`, this is only a simulation:
///
///          forge script script/Deploy.s.sol --rpc-url <url>
///
contract Deploy is Script {
    error NoRootRegistry(uint256 chainId);

    /// @dev The ENSv2 root registry of the chain, or `ROOT_REGISTRY` from the environment.
    function run() external returns (ContextResolver resolver, ContextDNSResolver dnsResolver) {
        IRegistry root = IRegistry(vm.envOr("ROOT_REGISTRY", address(ENSV2())));
        if (address(root).code.length == 0) revert NoRootRegistry(block.chainid);
        vm.startBroadcast();
        resolver = new ContextResolver{salt: 0}(root);
        dnsResolver = new ContextDNSResolver{salt: 0}();
        vm.stopBroadcast();
    }
}
