// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

import {IOwnedRegistry, IRegistry} from "../../src/vendor/ens-std/IRegistry.sol";
import {IERC165} from "../../src/vendor/ens-std/IStandards.sol";

/// @dev ENSv2 registry where anyone can set anything.
contract MockRegistry is IOwnedRegistry, IERC165 {
    struct Entry {
        address owner;
        address resolver;
        IRegistry subregistry;
    }

    mapping(string label => Entry) internal _entries;

    function set(string calldata label, address owner, address resolver, IRegistry subregistry) external {
        _entries[label] = Entry(owner, resolver, subregistry);
    }

    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IERC165).interfaceId || interfaceId == type(IRegistry).interfaceId
            || interfaceId == type(IOwnedRegistry).interfaceId;
    }

    function findOwner(string calldata label) external view returns (address) {
        return _entries[label].owner;
    }

    function getResolver(string calldata label) external view returns (address) {
        return _entries[label].resolver;
    }

    function getSubregistry(string calldata label) external view returns (IRegistry) {
        return _entries[label].subregistry;
    }

    function getParent() external pure returns (IRegistry, string memory) {
        return (IRegistry(address(0)), "");
    }
}
