// Vendored from ensdomains/ens-contracts 9a3a2db5e639d47ebe6f8850effd4f12407bf59e contracts/utils/ENSIP19.sol
// (coin type functions only: reverse name functions removed)
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

uint32 constant CHAIN_ID_ETH = 1;

uint256 constant COIN_TYPE_ETH = 60;
uint256 constant COIN_TYPE_DEFAULT = 1 << 31; // 0x8000_0000

/// @dev Coin type helpers for ENSIP-19.
/// https://docs.ens.domains/ensip/19
library ENSIP19 {
    /// @dev Extract Chain ID from `coinType`.
    /// @param coinType The coin type.
    /// @return The Chain ID or 0 if non-EVM Chain.
    function chainFromCoinType(uint256 coinType) internal pure returns (uint32) {
        if (coinType == COIN_TYPE_ETH) return CHAIN_ID_ETH;
        coinType ^= COIN_TYPE_DEFAULT;
        return uint32(coinType < COIN_TYPE_DEFAULT ? coinType : 0);
    }

    /// @dev Determine if Coin Type is for an EVM address.
    /// @param coinType The coin type.
    /// @return True if coin type represents an EVM address.
    function isEVMCoinType(uint256 coinType) internal pure returns (bool) {
        return coinType == COIN_TYPE_DEFAULT || chainFromCoinType(coinType) > 0;
    }
}
