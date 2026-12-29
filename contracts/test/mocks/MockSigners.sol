// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

import {IERC1271} from "../../src/vendor/openzeppelin/IERC1271.sol";
import {IERC7913SignatureVerifier} from "../../src/vendor/openzeppelin/IERC7913.sol";

/// @dev ERC-1271 account that approves hashes, regardless of the signature.
contract MockAccount is IERC1271 {
    mapping(bytes32 hash => bool) public approved;

    function approve(bytes32 hash) external {
        approved[hash] = true;
    }

    function isValidSignature(bytes32 hash, bytes calldata) external view returns (bytes4) {
        return approved[hash] ? IERC1271.isValidSignature.selector : bytes4(0xffffffff);
    }
}

/// @dev ERC-7913 verifier for P-256 using the EIP-7951 precompile.
///      key: `x || y`, signature: `r || s`.
contract P256Verifier is IERC7913SignatureVerifier {
    function verify(bytes calldata key, bytes32 hash, bytes calldata signature) external view returns (bytes4) {
        if (key.length != 64 || signature.length != 64) return 0xffffffff;
        (bool ok, bytes memory v) = address(0x100).staticcall(abi.encodePacked(hash, signature, key));
        return ok && v.length == 32 && uint256(bytes32(v)) == 1
            ? IERC7913SignatureVerifier.verify.selector
            : bytes4(0xffffffff);
    }
}

/// @dev Answers every call by reverting or returning fixed data.
contract MockFixed {
    bytes internal _data;
    bool internal _reverts;

    constructor(bytes memory data, bool reverts) {
        _data = data;
        _reverts = reverts;
    }

    fallback() external {
        bytes memory v = _data;
        bool reverts = _reverts;
        assembly {
            if reverts { revert(add(v, 32), mload(v)) }
            return(add(v, 32), mload(v))
        }
    }
}
