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

Enable FFI and filesystem permissions in `foundry.toml`:

```toml
ffi = true
fs_permissions = [
    { access = "read-write", path = "./deployments" }
]
```

Set up your `.env` (gitignored):

```bash
DEPLOYER_SAFE_ADDRESS=0xYourSafeAddress
SIGNER_ADDRESS=0xYourSignerAddress
HARDWARE_WALLET=trezor        # or ledger (default)
DERIVATION_PATH=m/44'/60'/0'/0/0
```

## Usage Guide

`DeployBase` is the primary entrypoint. It gives you everything you need for most deployment scripts: Safe transaction proposals, deterministic CREATE2/CREATE3 via CreateX, idempotency, and deployment state persistence — all in one base contract.

### Getting Started

Inherit `DeployBase`, initialize the Safe in `setUp()`, and deploy in `run()`:

```solidity
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {DeployBase} from "forge-deploy-utils/DeployBase.sol";
import {MyToken} from "../src/MyToken.sol";

contract DeployMyToken is DeployBase {
    function setUp() public {
        _initializeSafe();  // reads DEPLOYER_SAFE_ADDRESS + SIGNER_ADDRESS from env
    }

    function run() public {
        bytes32 salt = keccak256("MY_TOKEN_SALT_V0");
        bytes memory initCode = abi.encodePacked(
            type(MyToken).creationCode,
            abi.encode(deployerSafeAddress)  // constructor args
        );

        // Deploys via CREATE3. If the contract already exists at the
        // deterministic address, it logs "[safe] already deployed" and skips.
        (address token, bool isNew) = _deployCreate3(salt, initCode, "MyToken");

        if (isNew) {
            // Grant roles, configure state, etc.
            _proposeTransaction(
                token,
                abi.encodeCall(MyToken.grantRole, (MINTER_ROLE, minter)),
                "Grant MINTER_ROLE"
            );
        }

        // Persist the address for downstream scripts
        _saveDeploymentAddress("polygon", "MyToken", token);
    }
}
```

### Deploying a Proxy + Implementation

Use CREATE2 for implementations (address depends on bytecode — new bytecode = new address) and CREATE3 for proxies (address depends only on salt — stable across upgrades):

```solidity
import {DeployBase} from "forge-deploy-utils/DeployBase.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {MyModule} from "../src/MyModule.sol";

contract DeployMyModule is DeployBase {
    function setUp() public {
        _initializeSafe();
    }

    function run() public {
        // 1. Deploy implementation via CREATE2
        bytes32 implSalt = keccak256("MY_MODULE_IMPL_SALT_V0");
        bytes memory implInitCode = abi.encodePacked(
            type(MyModule).creationCode,
            abi.encode(telAddress, slashDestination)
        );

        address impl = _deployCreate2(
            implSalt,
            implInitCode,
            keccak256(implInitCode),
            "MyModule Implementation"
        );

        // 2. Deploy proxy via CREATE3
        bytes32 proxySalt = keccak256("MY_MODULE_PROXY_SALT_V0");
        bytes memory initData = abi.encodeCall(MyModule.initialize, (admin));
        bytes memory proxyInitCode = abi.encodePacked(
            type(ERC1967Proxy).creationCode,
            abi.encode(impl, initData)
        );

        (address proxy,) = _deployCreate3(proxySalt, proxyInitCode, "MyModule Proxy");

        // 3. Persist addresses
        _saveDeploymentAddress("polygon", "MyModuleImpl", impl);
        _saveDeploymentAddress("polygon", "MyModuleProxy", proxy);
    }
}
```

### Chaining Scripts with State Tracking

Deployment addresses persist to `deployments/{chainAlias}.json`. Later scripts load them:

```solidity
contract ConfigureMyModule is DeployBase {
    function setUp() public {
        _initializeSafe();
    }

    function run() public {
        // Load addresses saved by the deploy script
        address proxy = _loadDeploymentAddress("polygon", "MyModuleProxy");
        address token = _loadDeploymentAddress("polygon", "MyToken");

        require(proxy != address(0), "MyModuleProxy not deployed");

        // Configure using Safe transactions
        _proposeTransaction(
            proxy,
            abi.encodeCall(MyModule.setToken, (token)),
            "Set token on MyModule"
        );
    }
}
```

### Batching Multiple Calls

Use `_proposeTransactions()` to batch multiple calls into a single Safe transaction (atomic, all-or-nothing):

```solidity
address[] memory targets = new address[](3);
bytes[] memory datas = new bytes[](3);

targets[0] = token;
datas[0] = abi.encodeCall(IERC20.approve, (spender, amount));

targets[1] = module;
datas[1] = abi.encodeCall(MyModule.grantRole, (ADMIN_ROLE, admin));

targets[2] = module;
datas[2] = abi.encodeCall(MyModule.configure, (param1, param2));

_proposeTransactions(targets, datas, "Approve + Grant + Configure");
```

### Multi-Chain Deployment

For deploying across multiple chains, you can write your own fork loop using `DeployBase` directly:

```solidity
contract DeployMultiChain is DeployBase {
    struct Chain {
        string name;
        string rpcUrl;
        uint256 chainId;
    }

    Chain[] internal chains;

    function setUp() public {
        _initializeSafe();
        chains.push(Chain("polygon", vm.envString("POLYGON_RPC"), 137));
        chains.push(Chain("base", vm.envString("BASE_RPC"), 8453));
    }

    function run() public {
        for (uint256 i; i < chains.length; ++i) {
            vm.createSelectFork(chains[i].rpcUrl);
            currentNonce = safe.getNonce();  // re-sync after fork switch

            (address token,) = _deployCreate3(salt, initCode, "MyToken");
            _saveDeploymentAddress(chains[i].name, "MyToken", token);
        }
    }
}
```

Alternatively, `MultiChainDeployer` provides a structured two-pass abstraction if your project needs it — see the [MultiChainDeployer](#multichaindeployer) section below.

### Running Scripts

```bash
# Simulation (dry-run on fork — no wallet needed, instant feedback)
forge script script/Deploy.s.sol --rpc-url $RPC_URL --ffi

# Broadcast (signs with HW wallet, proposes to Safe Transaction Service)
forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast --ffi

# Verification (read-only, run after Safe owners execute the tx)
forge script script/Verify.s.sol --rpc-url $RPC_URL
```

### CREATE2 vs CREATE3: When to Use Which

| | CREATE2 | CREATE3 |
|---|---------|---------|
| **Address depends on** | salt + initcode (bytecode + constructor args) | salt only |
| **Use for** | Implementations — new bytecode naturally produces a new address | Proxies — address stays stable even when the impl address in the constructor changes |
| **Upgrade behavior** | Deploy new impl with same salt, get new address (clean) | Same salt = same address regardless of constructor args |

---

## Contract Reference

### `DeployBase`

The primary entrypoint. Inherits [SafeScriptBase](https://github.com/Recon-Fuzz/safe-utils) and adds CreateX deployment helpers with idempotency and JSON-based state tracking.

**Deployment:**

| Function | Returns | Description |
|----------|---------|-------------|
| `_deployCreate3(salt, initCode, label)` | `(address, bool)` | Deploy via CREATE3. Skips if already deployed. |
| `_deployCreate2(salt, initCode, initCodeHash, label)` | `address` | Deploy via CREATE2. Skips if already deployed. |

**Address computation:**

| Function | Description |
|----------|-------------|
| `_computeCreate3Address(guardedSalt)` | Pre-compute a CREATE3 address before deploying. |
| `_computeCreate2Address(guardedSalt, initCodeHash)` | Pre-compute a CREATE2 address before deploying. |
| `_computeProxyAdminAddress(proxy)` | Derive the OZ v5 ProxyAdmin address from a TransparentUpgradeableProxy. |

**State tracking:**

| Function | Description |
|----------|-------------|
| `_saveDeploymentAddress(alias, name, addr)` | Save an address to `deployments/{alias}.json`. |
| `_loadDeploymentAddress(alias, name)` | Load an address from `deployments/{alias}.json`. Returns `address(0)` if not found. |

**Inherited from SafeScriptBase:**

| Function | Description |
|----------|-------------|
| `_initializeSafe()` | Initialize for single-signer Safe. Call in `setUp()`. |
| `_initializeSafeMultiSig()` | Initialize for multi-sig Safe. Call in `setUp()`. |
| `_proposeTransaction(to, data, description)` | Propose a single call to the Safe. |
| `_proposeTransactions(targets[], datas[], description)` | Batch multiple calls into one Safe tx (via MultiSend). |
| `_proposeTransactionWithVerification(to, data, expectedAddr, description)` | Propose + verify code was deployed at expected address. |

**Constants:**

| Name | Value | Description |
|------|-------|-------------|
| `CREATEX` | `0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed` | CreateX factory (same on all EVM chains) |
| `PROXY_IMPLEMENTATION_SLOT` | EIP-1967 | Implementation storage slot |
| `PROXY_ADMIN_SLOT` | EIP-1967 | Admin storage slot |
| `PROXY_BEACON_SLOT` | EIP-1967 | Beacon storage slot |

### `MultiChainDeployer`

Extends `DeployBase` with a structured two-pass fork loop. Useful when you need to deploy on multiple chains and then configure cross-chain references (e.g., LayerZero peers).

Override `_deployOnChain()` (pass 1) and optionally `_configureOnChain()` (pass 2), then call `_runMultiChain()` from `run()`. Supports single-chain filtering via the `CHAIN` env var.

### `VerificationBase`

Post-deployment verification helpers. Inherit this in dedicated verification scripts that run after Safe transactions are executed.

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

**Guarded salt format:** `[20 bytes: Safe address][1 byte: 0x00][11 bytes: salt suffix]`

- The Safe address ensures only the Safe can deploy with this salt
- Byte 21 = `0x00` enables cross-chain replayability (same address on every chain)

| Function | Description |
|----------|-------------|
| `guardSalt(guard, originalSalt)` | Prepend the Safe address to a raw salt. |
| `extractGuard(guardedSalt)` | Extract the guard address from a guarded salt. |
| `getCreateXGuardedSalt(salt, sender)` | Replicate CreateX's internal salt transformation for address pre-computation. |

### `ICreateX`

Interface for the [CreateX](https://github.com/pcaversaccio/createx) deterministic deployer factory, deployed at `0xba5Ed099633D3B313e4D5F7bdc1305d3c28ba5Ed` on all EVM chains.

## Environment Variables

| Variable | Required | Description |
|----------|----------|-------------|
| `DEPLOYER_SAFE_ADDRESS` | Yes | The Gnosis Safe address that owns deployments |
| `SIGNER_ADDRESS` | Yes | An owner on the Safe (your address) |
| `HARDWARE_WALLET` | No | `trezor` or `ledger` (default: `ledger`) |
| `DERIVATION_PATH` | No | BIP44 path (default: `m/44'/60'/0'/0/0`) |
| `CHAIN` | No | Run on a single chain only (e.g., `polygon`) — used by `MultiChainDeployer` |

## Dependencies

- [safe-utils](https://github.com/Recon-Fuzz/safe-utils) — Gnosis Safe transaction proposal and simulation
- [forge-std](https://github.com/foundry-rs/forge-std) — Foundry standard library
