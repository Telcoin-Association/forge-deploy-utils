// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Safe} from "@safe-utils/Safe.sol";
import {console} from "forge-std/console.sol";
import {DeployBase} from "./DeployBase.sol";

/// @title MultiChainDeployer
/// @notice Extends DeployBase with multi-chain fork iteration and nonce re-sync.
/// @dev Provides a two-pass pattern: deploy on all chains first, then configure cross-chain references.
///
///      Usage:
///      1. Populate `allChains` in setUp()
///      2. Override `_deployOnChain()` for per-chain deployment logic
///      3. Optionally override `_configureOnChain()` for cross-chain configuration (pass 2)
///      4. Call `_runMultiChain()` from run()
///
///      Single-chain mode: set CHAIN env var to run on one chain only.
abstract contract MultiChainDeployer is DeployBase {
    using Safe for *;

    /// @notice Configuration for a single chain.
    struct ChainConfig {
        string name;
        string rpcUrl;
        uint256 chainId;
    }

    /// @notice All chains to deploy to. Populate in setUp().
    ChainConfig[] internal allChains;

    /// @notice Maps chain RPC URL to its fork ID for re-selection in pass 2.
    mapping(string => uint256) internal forkIdOf;

    // -------------------
    // Multi-Chain Runner
    // -------------------

    /// @notice Run deployment across all configured chains (or a single chain if CHAIN env var is set).
    /// @dev Two-pass pattern:
    ///      Pass 1: _deployOnChain() on each chain
    ///      Pass 2: _configureOnChain() on each chain (for cross-chain references)
    function _runMultiChain() internal {
        string memory targetChain = vm.envOr("CHAIN", string(""));
        uint256 len = allChains.length;

        // Pass 1: Deploy
        for (uint256 i; i < len; ++i) {
            if (bytes(targetChain).length > 0 && keccak256(bytes(allChains[i].name)) != keccak256(bytes(targetChain)))
            {
                continue;
            }

            uint256 forkId = vm.createSelectFork(allChains[i].rpcUrl);
            forkIdOf[allChains[i].rpcUrl] = forkId;
            currentNonce = safe.getNonce();

            console.log("\n=== [DEPLOY] %s (chainId: %s) ===", allChains[i].name, allChains[i].chainId);

            require(
                block.chainid == allChains[i].chainId,
                string.concat(
                    "Chain ID mismatch: expected ",
                    vm.toString(allChains[i].chainId),
                    " but connected to ",
                    vm.toString(block.chainid)
                )
            );

            _deployOnChain(allChains[i]);
        }

        // Pass 2: Configure cross-chain references
        for (uint256 i; i < len; ++i) {
            if (bytes(targetChain).length > 0 && keccak256(bytes(allChains[i].name)) != keccak256(bytes(targetChain)))
            {
                continue;
            }

            vm.selectFork(forkIdOf[allChains[i].rpcUrl]);
            currentNonce = safe.getNonce();

            console.log("\n=== [CONFIGURE] %s (chainId: %s) ===", allChains[i].name, allChains[i].chainId);

            _configureOnChain(allChains[i], i, len);
        }
    }

    // -------------------
    // Chain Name Helper
    // -------------------

    /// @notice Maps a chain ID to a human-readable name. Override to add custom chains.
    function _getChainName(uint256 chainId) internal pure virtual returns (string memory) {
        if (chainId == 1) return "mainnet";
        if (chainId == 11155111) return "sepolia";
        if (chainId == 8453) return "base";
        if (chainId == 84532) return "base-sepolia";
        if (chainId == 137) return "polygon";
        if (chainId == 80002) return "polygon-amoy";
        if (chainId == 42161) return "arbitrum";
        if (chainId == 421614) return "arbitrum-sepolia";
        if (chainId == 10) return "optimism";
        if (chainId == 11155420) return "optimism-sepolia";
        return "unknown";
    }

    // -------------------
    // Overrides
    // -------------------

    /// @notice Per-chain deployment logic. Called once per chain in pass 1.
    /// @param chain The chain being deployed to.
    function _deployOnChain(ChainConfig memory chain) internal virtual;

    /// @notice Per-chain configuration logic. Called once per chain in pass 2.
    /// @dev Override this for cross-chain setup (e.g., setting LayerZero peers).
    ///      Default implementation is a no-op.
    /// @param chain The chain being configured.
    /// @param chainIndex The index of this chain in allChains.
    /// @param totalChains The total number of chains.
    function _configureOnChain(ChainConfig memory chain, uint256 chainIndex, uint256 totalChains) internal virtual {}
}
