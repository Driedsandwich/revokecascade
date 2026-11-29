// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {AbstractCallback} from "@reactive/src/base/AbstractCallback.sol";
import {IPayable} from "@reactive/src/interfaces/IPayable.sol";

abstract contract ManagedPermission is AbstractCallback {
    error AddressRequired();
    error OwnerOnly();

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

    address public immutable owner;
    mapping(address subject => Permission) public permissions;

    constructor(IPayable proxy_, address reactive_) payable AbstractCallback(proxy_, reactive_) {
        if (address(proxy_) == address(0) || reactive_ == address(0)) revert AddressRequired();
        owner = msg.sender;
    }

    function coverDebt() external {
        if (msg.sender != owner) revert OwnerOnly();
        _coverDebt();
    }

    function grant(address reactive_, address subject) external onlyServiceProvider onlyCallbackSender(reactive_) {
        Permission storage permission = permissions[subject];
        if (permission.state != State.Unseen) return;
        permission.state = State.Granted;
        _grant(subject);
        emit GrantApplied(subject);
    }

    function revoke(address reactive_, address subject, uint64 attempt)
        external
        onlyServiceProvider
        onlyCallbackSender(reactive_)
    {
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
