// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Vm} from "forge-std/Vm.sol";
import {console} from "forge-std/console.sol";

/// @title VerificationBase
/// @notice Helpers for post-deployment verification: code existence, runtime codehash,
///         EIP-1967 proxy slot checks, and role assertions.
/// @dev Inherit this in your verification scripts. All functions are view/pure and revert on failure.
abstract contract VerificationBase {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @notice EIP-1967 implementation slot.
    bytes32 internal constant _EIP1967_IMPLEMENTATION_SLOT =
        0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;

    /// @notice EIP-1967 admin slot.
    bytes32 internal constant _EIP1967_ADMIN_SLOT = bytes32(uint256(keccak256("eip1967.proxy.admin")) - 1);

    /// @notice EIP-1967 beacon slot.
    bytes32 internal constant _EIP1967_BEACON_SLOT = bytes32(uint256(keccak256("eip1967.proxy.beacon")) - 1);

    // ---------------------
    // Code Existence Checks
    // ---------------------

    /// @notice Require that an address is non-zero and has deployed bytecode.
    function _requireCode(address addr, string memory label) internal view {
        require(addr != address(0), string.concat(label, ": zero address"));
        require(addr.code.length > 0, string.concat(label, ": no code"));
        console.log("[OK] has code: %s %s", label, addr);
    }

    /// @notice Require the deployed contract's runtime codehash equals an expected hash.
    /// @dev Avoid using this for contracts with immutables baked into runtime bytecode,
    ///      as immutable values change the codehash.
    function _requireRuntimeCodeHash(address deployed, bytes32 expectedHash, string memory label) internal view {
        bytes32 onchain = deployed.codehash;
        require(onchain == expectedHash, string.concat(label, ": runtime codehash mismatch"));
        console.log("[OK] runtime codehash matches: %s", label);
    }

    // -----------------
    // Proxy Slot Checks
    // -----------------

    /// @notice Read an address stored in a contract's storage slot.
    function _readAddressSlot(address target, bytes32 slot) internal view returns (address) {
        return address(uint160(uint256(vm.load(target, slot))));
    }

    /// @notice Verify the EIP-1967 implementation slot of a proxy.
    function _requireImplementation(address proxy, address expectedImpl, string memory label) internal view {
        address actual = _readAddressSlot(proxy, _EIP1967_IMPLEMENTATION_SLOT);
        require(actual == expectedImpl, string.concat(label, ": implementation slot mismatch"));
        console.log("[OK] %s implementation = %s", label, actual);
    }

    /// @notice Verify the EIP-1967 admin slot of a proxy.
    function _requireProxyAdmin(address proxy, address expectedAdmin, string memory label) internal view {
        address actual = _readAddressSlot(proxy, _EIP1967_ADMIN_SLOT);
        require(actual == expectedAdmin, string.concat(label, ": admin slot mismatch"));
        console.log("[OK] %s proxyAdmin = %s", label, actual);
    }

    /// @notice Verify the EIP-1967 beacon slot of a beacon proxy.
    function _requireBeacon(address proxy, address expectedBeacon, string memory label) internal view {
        address actual = _readAddressSlot(proxy, _EIP1967_BEACON_SLOT);
        require(actual == expectedBeacon, string.concat(label, ": beacon slot mismatch"));
        console.log("[OK] %s beacon = %s", label, actual);
    }

    // -----------
    // Role Checks
    // -----------

    /// @notice Verify that an account has a specific role on an AccessControl contract.
    /// @dev Calls hasRole(bytes32,address) on the target.
    function _requireRole(address target, bytes32 role, address account, string memory label) internal view {
        (bool success, bytes memory result) =
            target.staticcall(abi.encodeWithSignature("hasRole(bytes32,address)", role, account));
        require(success, string.concat(label, ": hasRole call failed"));
        require(abi.decode(result, (bool)), string.concat(label, ": role not granted"));
        console.log("[OK] %s: role granted to %s", label, account);
    }

    /// @notice Verify that an account is the Ownable owner of a contract.
    function _requireOwner(address target, address expectedOwner, string memory label) internal view {
        (bool success, bytes memory result) = target.staticcall(abi.encodeWithSignature("owner()"));
        require(success, string.concat(label, ": owner() call failed"));
        address actual = abi.decode(result, (address));
        require(actual == expectedOwner, string.concat(label, ": owner mismatch"));
        console.log("[OK] %s owner = %s", label, actual);
    }
}
