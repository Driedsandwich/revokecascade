// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AbstractReactive} from "reactive-lib/abstract-base/AbstractReactive.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {ManagedPermission} from "./ManagedPermission.sol";
import {Scopes} from "./Scopes.sol";

contract CascadeReactive is AbstractReactive {
    error AddressRequired();

    uint256 public constant GRANTED_TOPIC = uint256(keccak256("Granted(address,(uint256,address,bytes32))"));
    uint256 public constant REVOKED_TOPIC = uint256(keccak256("Revoked(address,bytes32,uint8,uint64)"));
    uint64 public constant CALLBACK_GAS = 1_000_000;

    struct Mirror {
        uint8 scopes;
        uint64 lastAttempt;
    }

    address public immutable roster;
    address public immutable vault;
    address public immutable allowanceManager;
    bytes32 private immutable vaultScopeHash;
    bytes32 private immutable allowanceScopeHash;

    mapping(address subject => Mirror) public mirror;

    constructor(address roster_, address vault_, address allowanceManager_) payable {
        if (roster_ == address(0) || vault_ == address(0) || allowanceManager_ == address(0)) revert AddressRequired();
        roster = roster_;
        vault = vault_;
        allowanceManager = allowanceManager_;
        vaultScopeHash = keccak256(abi.encode(Scopes.vault(vault_)));
        allowanceScopeHash = keccak256(abi.encode(Scopes.allowance(allowanceManager_)));
        if (!vm) {
            service.subscribe(
                Scopes.BASE_SEPOLIA, roster_, GRANTED_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
            );
            service.subscribe(
                Scopes.BASE_SEPOLIA, roster_, REVOKED_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
            );
        }
    }

    function isReactVm() external view returns (bool) {
        return vm;
    }

    function react(IReactive.LogRecord calldata log) external override vmOnly {
        if (log.chain_id != Scopes.BASE_SEPOLIA || log._contract != roster) return;
        if (log.topic_1 == 0 || log.topic_1 > type(uint160).max) return;
        // The high bits of the indexed address were checked above.
        // forge-lint: disable-next-line(unsafe-typecast)
        address subject = address(uint160(log.topic_1));

        if (log.topic_0 == GRANTED_TOPIC) {
            _rememberGrant(subject, keccak256(log.data));
        } else if (log.topic_0 == REVOKED_TOPIC && log.topic_2 != 0 && log.data.length == 64) {
            (uint256 scopes, uint256 attempt) = abi.decode(log.data, (uint256, uint256));
            if (scopes == 0 || scopes > Scopes.ALL || attempt == 0 || attempt > type(uint64).max) return;
            // Both values were bounded before narrowing.
            // forge-lint: disable-next-line(unsafe-typecast)
            _fanOutRevocation(subject, uint8(scopes), uint64(attempt));
        }
    }

    function _rememberGrant(address subject, bytes32 scopeHash) private {
        Mirror storage entry = mirror[subject];
        if (entry.lastAttempt != 0) return;

        bytes memory payload = abi.encodeCall(ManagedPermission.grant, (address(0), subject));
        if (scopeHash == vaultScopeHash) {
            entry.scopes |= Scopes.VAULT_OPERATOR;
            emit Callback(Scopes.BASE_SEPOLIA, vault, CALLBACK_GAS, payload);
        } else if (scopeHash == allowanceScopeHash) {
            entry.scopes |= Scopes.TOKEN_ALLOWANCE;
            emit Callback(Scopes.UNICHAIN_SEPOLIA, allowanceManager, CALLBACK_GAS, payload);
        }
    }

    function _fanOutRevocation(address subject, uint8 snapshot, uint64 attempt) private {
        Mirror storage entry = mirror[subject];
        if (attempt <= entry.lastAttempt) return;

        // The snapshot also covers grants whose logs have been delayed or missed.
        uint8 scopes = entry.scopes | snapshot;
        entry.scopes = scopes;
        entry.lastAttempt = attempt;
        bytes memory payload = abi.encodeCall(ManagedPermission.revoke, (address(0), subject, attempt));
        if (scopes & Scopes.VAULT_OPERATOR != 0) emit Callback(Scopes.BASE_SEPOLIA, vault, CALLBACK_GAS, payload);
        if (scopes & Scopes.TOKEN_ALLOWANCE != 0) {
            emit Callback(Scopes.UNICHAIN_SEPOLIA, allowanceManager, CALLBACK_GAS, payload);
        }
    }
}
