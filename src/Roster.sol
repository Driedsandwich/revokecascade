// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Scopes} from "./Scopes.sol";

/// @notice The single Base Sepolia control plane for two fixed permission scopes.
contract Roster {
    error AddressRequired();
    error OwnerOnly();
    error UnknownScope(uint8 scopeId);
    error SubjectRevoked(address subject);
    error NoGrants(address subject);
    error ReasonRequired();

    event Granted(address indexed subject, Scopes.Scope scope);
    event Revoked(address indexed subject, bytes32 indexed reason, uint8 scopes, uint64 attempt);

    struct Entry {
        uint8 scopes;
        uint64 attempt;
        bytes32 reason;
    }

    address public immutable owner;
    address public immutable vault;
    address public immutable allowanceManager;
    mapping(address subject => Entry) public entries;

    constructor(address vault_, address allowanceManager_) {
        if (vault_ == address(0) || allowanceManager_ == address(0)) revert AddressRequired();
        owner = msg.sender;
        vault = vault_;
        allowanceManager = allowanceManager_;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert OwnerOnly();
        _;
    }

    function scope(uint8 scopeId) public view returns (Scopes.Scope memory) {
        if (scopeId == Scopes.VAULT_OPERATOR) return Scopes.vault(vault);
        if (scopeId == Scopes.TOKEN_ALLOWANCE) return Scopes.allowance(allowanceManager);
        revert UnknownScope(scopeId);
    }

    /// @dev Repeating an existing grant can resend a lost grant callback without refreshing a live allowance.
    function grant(address subject, uint8 scopeId) external onlyOwner {
        if (subject == address(0)) revert AddressRequired();
        Scopes.Scope memory permission = scope(scopeId);
        Entry storage entry = entries[subject];
        if (entry.attempt != 0) revert SubjectRevoked(subject);
        entry.scopes |= scopeId;
        emit Granted(subject, permission);
    }

    /// @dev A new attempt resends all of this subject's revocations after a failed delivery.
    function revoke(address subject, bytes32 reason) external onlyOwner {
        if (reason == bytes32(0)) revert ReasonRequired();
        Entry storage entry = entries[subject];
        if (entry.scopes == 0) revert NoGrants(subject);
        uint64 attempt = ++entry.attempt;
        entry.reason = reason;
        emit Revoked(subject, reason, entry.scopes, attempt);
    }
}
