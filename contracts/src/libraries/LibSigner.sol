// SPDX-License-Identifier: MIT
pragma solidity >=0.8.24;

import {IERC1271} from "../vendor/openzeppelin/IERC1271.sol";
import {IERC7913SignatureVerifier} from "../vendor/openzeppelin/IERC7913.sol";

/// @dev ERC-7913 signature check: asks "did `signer` sign this?" instead of recovering who did.
///
///      | `signer`             | Verified by                                         |
///      | -------------------- | --------------------------------------------------- |
///      | 20 bytes             | ECDSA, otherwise ERC-1271 if the address has code   |
///      | more (address + key) | `IERC7913SignatureVerifier(address).verify(key, …)` |
///      | less                 | never valid                                         |
///
///      Differs from OpenZeppelin v5.4 `SignatureChecker`: ECDSA is tried even if the address has code,
///      so an account keeps working as a signer after an EIP-7702 delegation.
///
library LibSigner {
    /// @dev secp256k1n / 2: signatures with a larger `s` are malleable (EIP-2).
    uint256 private constant MAX_S = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;

    /// @dev Determine if `signature` is a valid signature of `hash` by `signer`.
    ///      Never reverts because of the signer, its verifier, or the signature.
    /// @param signer The ERC-7913 signer.
    /// @param hash The signed hash.
    /// @param signature The signature, in the format of the signer.
    /// @return `true` if valid.
    function isValidSignature(bytes memory signer, bytes32 hash, bytes memory signature) internal view returns (bool) {
        if (signer.length < 20) return false;
        address account = address(bytes20(signer));
        if (signer.length == 20) {
            return _isValidECDSA(account, hash, signature)
                || _callReturnsSelector(account, abi.encodeCall(IERC1271.isValidSignature, (hash, signature)));
        }
        bytes memory key = new bytes(signer.length - 20);
        assembly ("memory-safe") {
            mcopy(add(key, 32), add(signer, 52), mload(key))
        }
        return _callReturnsSelector(account, abi.encodeCall(IERC7913SignatureVerifier.verify, (key, hash, signature)));
    }

    /// @dev Check a 65-byte `r || s || v` signature.
    function _isValidECDSA(address account, bytes32 hash, bytes memory signature) private pure returns (bool) {
        if (signature.length != 65) return false;
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly ("memory-safe") {
            r := mload(add(signature, 32))
            s := mload(add(signature, 64))
            v := byte(0, mload(add(signature, 96)))
        }
        if (uint256(s) > MAX_S) return false;
        address signed = ecrecover(hash, v, r, s); // null if invalid
        return signed != address(0) && signed == account;
    }

    /// @dev Determine if a call succeeds and returns its own selector (ERC-1271 and ERC-7913 magic value).
    ///      `false` if `target` has no code.
    function _callReturnsSelector(address target, bytes memory call) private view returns (bool) {
        (bool ok, bytes memory v) = target.staticcall(call);
        return ok && v.length >= 32 && bytes32(v) == bytes32(bytes4(call));
    }
}
