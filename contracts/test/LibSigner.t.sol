// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test, Vm} from "forge-std/Test.sol";

import {LibSigner} from "../src/libraries/LibSigner.sol";
import {IERC7913SignatureVerifier} from "../src/vendor/openzeppelin/IERC7913.sol";
import {MockAccount, MockFixed, P256Verifier} from "./mocks/MockSigners.sol";

contract LibSignerTest is Test {
    uint256 constant N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    bytes32 constant HASH = keccak256("hash");

    Vm.Wallet wallet = vm.createWallet("wallet");

    function _sign() internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(wallet.privateKey, HASH);
        return abi.encodePacked(r, s, v);
    }

    function _isValid(bytes memory signer, bytes memory signature) internal view returns (bool) {
        return LibSigner.isValidSignature(signer, HASH, signature);
    }

    function test_ecdsa() external view {
        bytes memory signer = abi.encodePacked(wallet.addr);
        assertTrue(_isValid(signer, _sign()));
        assertFalse(LibSigner.isValidSignature(signer, keccak256("other"), _sign()));
        assertFalse(_isValid(abi.encodePacked(address(1234)), _sign()));
        assertFalse(_isValid(signer, ""));
        assertFalse(_isValid(signer, abi.encodePacked(_sign(), uint8(0))));
    }

    /// @dev `ecrecover` returns null for an invalid signature.
    function test_ecdsa_nullSigner() external view {
        assertFalse(_isValid(abi.encodePacked(address(0)), new bytes(65)));
    }

    function test_ecdsa_malleable() external view {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(wallet.privateKey, HASH);
        bytes32 flipped = bytes32(N - uint256(s));
        assertEq(ecrecover(HASH, v ^ 7, r, flipped), wallet.addr);
        assertFalse(_isValid(abi.encodePacked(wallet.addr), abi.encodePacked(r, flipped, v ^ 7)));
    }

    /// @dev An EIP-7702 account has code, but its key still signs for it.
    function test_ecdsa_delegated() external {
        vm.etch(wallet.addr, abi.encodePacked(hex"ef0100", address(1234)));
        assertTrue(_isValid(abi.encodePacked(wallet.addr), _sign()));
    }

    function test_erc1271() external {
        MockAccount account = new MockAccount();
        assertFalse(_isValid(abi.encodePacked(account), "any"));
        account.approve(HASH);
        assertTrue(_isValid(abi.encodePacked(account), "any"));
    }

    /// forge-config: default.evm_version = "osaka"
    function test_erc7913_p256() external {
        P256Verifier verifier = new P256Verifier();
        (uint256 x, uint256 y) = vm.publicKeyP256(1234);
        (bytes32 r, bytes32 s) = vm.signP256(1234, HASH);
        assertTrue(_isValid(abi.encodePacked(verifier, x, y), abi.encodePacked(r, s)));
        assertFalse(_isValid(abi.encodePacked(verifier, x, y), abi.encodePacked(s, r)));
        (x, y) = vm.publicKeyP256(5678);
        assertFalse(_isValid(abi.encodePacked(verifier, x, y), abi.encodePacked(r, s)));
    }

    function test_erc7913_badVerifier() external {
        bytes4 magic = IERC7913SignatureVerifier.verify.selector;
        assertTrue(_isValid(abi.encodePacked(new MockFixed(abi.encode(magic), false), "key"), ""));
        assertFalse(_isValid(abi.encodePacked(new MockFixed(abi.encode(magic), true), "key"), ""), "reverts");
        assertFalse(_isValid(abi.encodePacked(new MockFixed(abi.encodePacked(magic), false), "key"), ""), "short");
        assertFalse(_isValid(abi.encodePacked(new MockFixed(abi.encode(true), false), "key"), ""), "bool");
        assertFalse(_isValid(abi.encodePacked(address(1234), "key"), ""), "no code");
        assertFalse(_isValid(abi.encodePacked(wallet.addr, "key"), _sign()), "eoa with key");
    }

    function test_tooShort(bytes memory signer) external view {
        vm.assume(signer.length < 20);
        assertFalse(_isValid(signer, _sign()));
    }
}
