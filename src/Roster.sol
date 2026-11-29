// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {Scopes} from "./Scopes.sol";

/// @notice The single Base Sepolia control plane for two fixed permission scopes.
contract Roster {
    error AddressRequired();
    error OwnerOnly();
    error UnknownScope(uint8 scopeId);
    error SubjectRevoked(address subject);
    error NoGrants(address subject);
    error ReasonRequired();
    error DestinationsAlreadySet();
    error DestinationsNotSet();

    event Granted(address indexed subject, Scopes.Scope scope);
    event Revoked(address indexed subject, bytes32 indexed reason, uint8 scopes, uint64 attempt);

    struct Entry {
        uint8 scopes;
        uint64 attempt;
        bytes32 reason;
    }

    address public immutable owner;
    address public vault;
    address public allowanceManager;
    mapping(address subject => Entry) public entries;

    constructor() {
        owner = msg.sender;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert OwnerOnly();
        _;
    }

    /// @notice Enables grants after both fixed destinations are configured on Lasna.
    function setDestinations(address vault_, address allowanceManager_) external onlyOwner {
        if (vault != address(0)) revert DestinationsAlreadySet();
        if (vault_ == address(0) || allowanceManager_ == address(0)) revert AddressRequired();
        vault = vault_;
        allowanceManager = allowanceManager_;
    }

    function scope(uint8 scopeId) public view returns (Scopes.Scope memory) {
        if (vault == address(0)) revert DestinationsNotSet();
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
