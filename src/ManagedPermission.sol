// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AbstractCallback} from "reactive-lib/abstract-base/AbstractCallback.sol";

abstract contract ManagedPermission is AbstractCallback {
    error AddressRequired();

    enum State {
        Unseen,
        Granted,
        Revoked
    }

    struct Permission {
        State state;
        uint64 revokedAt;
        uint64 lastAttempt;
    }

    event GrantApplied(address indexed subject);
    event RevocationApplied(address indexed subject, uint64 indexed attempt, uint64 revokedAt);

    mapping(address subject => Permission) public permissions;

    constructor(address proxy, address reactiveDeployer) payable AbstractCallback(proxy) {
        if (proxy == address(0) || reactiveDeployer == address(0)) revert AddressRequired();
        // The callback proxy identifies the Reactive deployer in the first ABI argument.
        rvm_id = reactiveDeployer;
    }

    function grant(address rvmId, address subject) external authorizedSenderOnly rvmIdOnly(rvmId) {
        Permission storage permission = permissions[subject];
        if (permission.state != State.Unseen) return;
        permission.state = State.Granted;
        _grant(subject);
        emit GrantApplied(subject);
    }

    function revoke(address rvmId, address subject, uint64 attempt) external authorizedSenderOnly rvmIdOnly(rvmId) {
        Permission storage permission = permissions[subject];
        if (attempt <= permission.lastAttempt) return;
        bool first = permission.state != State.Revoked;
        if (first) {
            permission.state = State.Revoked;
            // uint64 accommodates Unix-second block timestamps.
            // forge-lint: disable-next-line(unsafe-typecast)
            permission.revokedAt = uint64(block.timestamp);
        }
        permission.lastAttempt = attempt;
        if (first) _revoke(subject);
        emit RevocationApplied(subject, attempt, permission.revokedAt);
    }

    function _grant(address subject) internal virtual {}
    function _revoke(address subject) internal virtual {}
}
