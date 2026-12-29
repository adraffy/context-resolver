// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

import {EIP3668, OffchainLookup} from "ens-std/EIP3668.sol";
import {IExtendedDNSResolver} from "ens-std/IResolverProfiles.sol";

/// @dev How ENSv1 `OffchainDNSResolver` relays a lookup, after it has verified the TXT record.
///      https://github.com/ensdomains/ens-contracts/blob/staging/contracts/dnsregistrar/OffchainDNSResolver.sol
contract MockOffchainDNSResolver {
    function resolve(address target, bytes calldata name, bytes calldata query, bytes calldata context)
        external
        view
        returns (bytes memory)
    {
        return _relay(target, name, abi.encodeCall(IExtendedDNSResolver.resolve, (name, query, context)));
    }

    function resolveCallback(bytes calldata response, bytes calldata extraData) external view returns (bytes memory) {
        (bytes memory name, bytes memory query, bytes4 selector) = abi.decode(extraData, (bytes, bytes, bytes4));
        (bytes memory targetData, address targetResolver) = abi.decode(query, (bytes, address));
        return
            _relay(
                targetResolver, name, abi.encodeWithSelector(selector, response, abi.encode(targetData, address(this)))
            );
    }

    function _relay(address target, bytes memory name, bytes memory data) internal view returns (bytes memory) {
        (bool ok, bytes memory v) = target.staticcall(data);
        if (ok) return abi.decode(v, (bytes));
        if (bytes4(v) != OffchainLookup.selector) {
            assembly {
                revert(add(v, 32), mload(v))
            }
        }
        assembly {
            mstore(add(v, 4), sub(mload(v), 4))
            v := add(v, 4)
        }
        EIP3668.Params memory p = EIP3668.decode(v);
        require(p.sender == target, "InvalidOperation");
        revert OffchainLookup(
            address(this),
            p.urls,
            p.callData,
            this.resolveCallback.selector,
            abi.encode(name, p.extraData, p.callbackFunction)
        );
    }
}
