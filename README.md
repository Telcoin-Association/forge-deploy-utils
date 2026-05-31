# forge-deploy-utils

Shared Foundry deployment utilities for Safe-based, deterministic multi-chain deployments via CreateX.

## Overview

This library provides a set of abstract contracts that Telcoin Solidity projects inherit to get production-grade deployment scripting out of the box:

- **Safe-first** — all transactions are proposed to a Gnosis Safe (simulation or broadcast with hardware wallet signing)
- **Deterministic addresses** — CREATE2/CREATE3 deployments via [CreateX](https://github.com/pcaversaccio/createx) with guarded salts
- **Idempotent** — scripts skip contracts that are already deployed
- **Multi-chain** — deploy to multiple chains in a single script invocation
- **State tracking** — persist deployment addresses to JSON for downstream scripts
- **Verification** — post-deployment checks for proxy slots, codehashes, roles, and ownership

## Installation

```bash
forge install Telcoin-Association/forge-deploy-utils
```

Add remappings to `remappings.txt`:

```
forge-deploy-utils/=lib/forge-deploy-utils/src/
```

safe-utils is included as a transitive dependency. Add its remappings as well:

```
@safe-utils/=lib/forge-deploy-utils/lib/safe-utils/src/
safe-smart-account/=lib/forge-deploy-utils/lib/safe-utils/lib/safe-smart-account/contracts/
solidity-http/=lib/forge-deploy-utils/lib/safe-utils/lib/solidity-http/src/
solidity-stringutils/=lib/forge-deploy-utils/lib/safe-utils/lib/solidity-stringutils/src/
```

Enable FFI in `foundry.toml` (required for hardware wallet signing):

```toml
ffi = true
```

## Contracts

### `DeployBase`

Core deployment contract. Inherits `SafeScriptBase` from safe-utils and adds CreateX helpers.

```solidity
import {DeployBase} from "forge-deploy-utils/DeployBase.sol";

contract MyDeploy is DeployBase {
    function setUp() public {
        _initializeSafe();
    }

    function run() public {
        bytes32 salt = keccak256("MY_CONTRACT_SALT_V0");
        bytes memory initCode = type(MyContract).creationCode;

        // Deploys via CREATE3. Skips if already deployed.
        (address addr, bool isNew) = _deployCreate3(salt, initCode, "MyContract");
    }
}
```

**Key functions:**

| Function | Description |
|----------|-------------|
| `_deployCreate3(salt, initCode, label)` | Deploy via CREATE3. Returns `(address, bool)`. Idempotent. |
| `_deployCreate2(salt, initCode, initCodeHash, label)` | Deploy via CREATE2. Returns `address`. Idempotent. |
| `_computeCreate3Address(guardedSalt)` | Pre-compute a CREATE3 address. |
| `_computeCreate2Address(guardedSalt, initCodeHash)` | Pre-compute a CREATE2 address. |
| `_computeProxyAdminAddress(proxy)` | Derive the OZ ProxyAdmin address from a TUP proxy. |
| `_saveDeploymentAddress(alias, name, addr)` | Save an address to `deployments/{alias}.json`. |
| `_loadDeploymentAddress(alias, name)` | Load an address from `deployments/{alias}.json`. |

All deployment functions guard the salt with the Safe address, verify the guard, check if code already exists at the expected address, and propose the transaction to the Safe with post-deployment verification.

### `MultiChainDeployer`

Extends `DeployBase` with multi-chain fork iteration and nonce re-sync.

```solidity
import {MultiChainDeployer} from "forge-deploy-utils/MultiChainDeployer.sol";

contract MyMultiChainDeploy is MultiChainDeployer {
    function setUp() public {
        _initializeSafe();

        allChains.push(ChainConfig("polygon", vm.envString("POLYGON_RPC"), 137));
        allChains.push(ChainConfig("base", vm.envString("BASE_RPC"), 8453));
    }

    function run() public {
        _runMultiChain(); // iterates all chains
    }

    function _deployOnChain(ChainConfig memory chain) internal override {
        // Deploy logic per chain (pass 1)
        (address addr,) = _deployCreate3(salt, initCode, "MyContract");
        _saveDeploymentAddress(chain.name, "MyContract", addr);
    }

    function _configureOnChain(
        ChainConfig memory chain,
        uint256 chainIndex,
        uint256 totalChains
    ) internal override {
        // Cross-chain config (pass 2) — e.g. setting bridge peers
    }
}
```

**Two-pass pattern:**
1. **Pass 1** (`_deployOnChain`): Deploys contracts on each chain. Fork-switches and re-syncs the Safe nonce automatically.
2. **Pass 2** (`_configureOnChain`): Configures cross-chain references after all deployments are complete.

**Single-chain mode:** Set the `CHAIN` env var to run on just one chain:

```bash
CHAIN=polygon forge script script/Deploy.s.sol
```

#### Deployment State Tracking

`DeployBase` includes JSON-based persistence for deployment addresses, keyed by chain name. Reads and writes to `deployments/{chainAlias}.json`.

```solidity
// Save after deploying
_saveDeploymentAddress("polygon", "StakingProxy", proxyAddr);

// Load in a later script
address proxy = _loadDeploymentAddress("polygon", "StakingProxy");
```

Add filesystem permissions in `foundry.toml`:

```toml
fs_permissions = [
    { access = "read-write", path = "./deployments" }
]
```

### `VerificationBase`

Post-deployment verification helpers. Inherit this in dedicated verification scripts that run after Safe transactions are executed.

```solidity
import {VerificationBase} from "forge-deploy-utils/VerificationBase.sol";

contract VerifyMyDeploy is VerificationBase {
    function run() public view {
        address proxy = vm.envAddress("MY_PROXY");
        address impl = vm.envAddress("MY_IMPL");
        address safe = vm.envAddress("SAFE");

        _requireCode(proxy, "MyProxy");
        _requireCode(impl, "MyImpl");
        _requireImplementation(proxy, impl, "MyProxy");
        _requireOwner(proxyAdmin, safe, "ProxyAdmin");
        _requireRole(proxy, DEFAULT_ADMIN_ROLE, safe, "MyProxy admin");
    }
}
```

**Key functions:**

| Function | Description |
|----------|-------------|
| `_requireCode(addr, label)` | Assert address is non-zero and has bytecode. |
| `_requireRuntimeCodeHash(addr, hash, label)` | Assert runtime codehash matches compiled artifact. |
| `_requireImplementation(proxy, impl, label)` | Assert EIP-1967 implementation slot. |
| `_requireProxyAdmin(proxy, admin, label)` | Assert EIP-1967 admin slot. |
| `_requireBeacon(proxy, beacon, label)` | Assert EIP-1967 beacon slot. |
| `_requireRole(target, role, account, label)` | Assert AccessControl role is granted. |
| `_requireOwner(target, owner, label)` | Assert Ownable owner. |

### `SaltMath`

Library for constructing guarded salts compatible with CreateX's `_guard()` mechanism.

```solidity
import {SaltMath} from "forge-deploy-utils/libraries/SaltMath.sol";

bytes32 raw = keccak256("MY_SALT_V0");
bytes32 guarded = SaltMath.guardSalt(safeAddress, raw);
address guard = SaltMath.extractGuard(guarded);

// For address pre-computation
bytes32 createXSalt = SaltMath.getCreateXGuardedSalt(guarded, safeAddress);
```

**Guarded salt format:** `[20 bytes: Safe address][1 byte: 0x00][11 bytes: salt suffix]`

- The Safe address ensures only the Safe can deploy with this salt
- Byte 21 = `0x00` enables cross-chain replayability (same address on every chain)

### `ICreateX`

Interface for the [CreateX](https://github.com/pcaversaccio/createx) deterministic deployer factory, deployed at `0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed` on all EVM chains.

## Environment Variables

| Variable | Required | Description |
|----------|----------|-------------|
| `DEPLOYER_SAFE_ADDRESS` | Yes | The Gnosis Safe address that owns deployments |
| `SIGNER_ADDRESS` | Yes | An owner on the Safe (your address) |
| `HARDWARE_WALLET` | No | `trezor` or `ledger` (default: `ledger`) |
| `DERIVATION_PATH` | No | BIP44 path (default: `m/44'/60'/0'/0/0`) |
| `CHAIN` | No | Run on a single chain only (e.g., `polygon`) |

## Running Scripts

```bash
# Simulation (dry-run on fork, no wallet needed)
forge script script/Deploy.s.sol --rpc-url $RPC_URL

# Broadcast (signs with HW wallet, proposes to Safe Transaction Service)
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --ffi

# Verification (read-only, run after Safe execution)
forge script script/Verify.s.sol --rpc-url $RPC_URL
```

## Dependencies

- [safe-utils](https://github.com/Recon-Fuzz/safe-utils) — Gnosis Safe transaction proposal and simulation
- [forge-std](https://github.com/foundry-rs/forge-std) — Foundry standard library
