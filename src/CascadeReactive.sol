// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

import {AbstractReactive} from "@reactive/src/base/AbstractReactive.sol";
import {ISystemContract} from "@reactive/src/interfaces/ISystemContract.sol";
import {ManagedPermission} from "./ManagedPermission.sol";
import {Scopes} from "./Scopes.sol";

contract CascadeReactive is AbstractReactive {
    error AddressRequired();
    error OwnerOnly();
    error DestinationsAlreadySet();

    event RevocationRequested(
        address indexed subject, uint64 indexed attempt, bytes32 indexed originTxHash, uint8 scopes
    );

    uint256 public constant GRANTED_TOPIC = uint256(keccak256("Granted(address,(uint256,address,bytes32))"));
    uint256 public constant REVOKED_TOPIC = uint256(keccak256("Revoked(address,bytes32,uint8,uint64)"));
    uint64 public constant CALLBACK_GAS = 1_000_000;

    struct Mirror {
        uint8 scopes;
        uint64 lastAttempt;
    }

    address public immutable owner;
    address public immutable roster;
    address public vault;
    address public allowanceManager;
    bytes32 private vaultScopeHash;
    bytes32 private allowanceScopeHash;

    mapping(address subject => Mirror) public mirror;

    constructor(address roster_) payable {
        if (roster_ == address(0)) revert AddressRequired();
        owner = msg.sender;
        roster = roster_;
        SYSTEM.subscribe(Scopes.BASE_SEPOLIA, roster_, GRANTED_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(Scopes.BASE_SEPOLIA, roster_, REVOKED_TOPIC, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert OwnerOnly();
        _;
    }

    /// @notice Sets the two routes once their destinations have been deployed with this callback sender.
    function setDestinations(address vault_, address allowanceManager_) external onlyOwner {
        if (vault != address(0)) revert DestinationsAlreadySet();
        if (vault_ == address(0) || allowanceManager_ == address(0)) revert AddressRequired();
        vault = vault_;
        allowanceManager = allowanceManager_;
        vaultScopeHash = keccak256(abi.encode(Scopes.vault(vault_)));
        allowanceScopeHash = keccak256(abi.encode(Scopes.allowance(allowanceManager_)));
    }

    function coverDebt() external onlyOwner {
        _coverDebt();
    }

    function react(LogRecord calldata log_) external override onlySystem {
        if (vault == address(0) || log_.chainId != Scopes.BASE_SEPOLIA || log_.contractAddress != roster) return;
        if (log_.topic1 == 0 || log_.topic1 > type(uint160).max) return;
        // The high bits of the indexed address were checked above.
        // forge-lint: disable-next-line(unsafe-typecast)
        address subject = address(uint160(log_.topic1));

        if (log_.topic0 == GRANTED_TOPIC) {
            _rememberGrant(subject, keccak256(log_.data));
        } else if (log_.topic0 == REVOKED_TOPIC && log_.topic2 != 0 && log_.data.length == 64) {
            (uint256 scopes, uint256 attempt) = abi.decode(log_.data, (uint256, uint256));
            if (scopes == 0 || scopes > Scopes.ALL || attempt == 0 || attempt > type(uint64).max) return;
            // Both values were bounded before narrowing.
            // forge-lint: disable-next-line(unsafe-typecast)
            _fanOutRevocation(subject, uint8(scopes), uint64(attempt), bytes32(log_.txHash));
        }
    }

    function _rememberGrant(address subject, bytes32 scopeHash) private {
        Mirror storage entry = mirror[subject];
        if (entry.lastAttempt != 0) return;

        bytes memory payload = abi.encodeCall(ManagedPermission.grant, (address(0), subject));
        if (scopeHash == vaultScopeHash) {
            entry.scopes |= Scopes.VAULT_OPERATOR;
            _requestCallback(Scopes.BASE_SEPOLIA, vault, payload);
        } else if (scopeHash == allowanceScopeHash) {
            entry.scopes |= Scopes.TOKEN_ALLOWANCE;
            _requestCallback(Scopes.UNICHAIN_SEPOLIA, allowanceManager, payload);
        }
    }

    function _fanOutRevocation(address subject, uint8 snapshot, uint64 attempt, bytes32 originTxHash) private {
        Mirror storage entry = mirror[subject];
        if (attempt <= entry.lastAttempt) return;

        // The snapshot also covers grants whose logs have been delayed or missed.
        uint8 scopes = entry.scopes | snapshot;
        entry.scopes = scopes;
        entry.lastAttempt = attempt;
        bytes memory payload = abi.encodeCall(ManagedPermission.revoke, (address(0), subject, attempt));
        if (scopes & Scopes.VAULT_OPERATOR != 0) _requestCallback(Scopes.BASE_SEPOLIA, vault, payload);
        if (scopes & Scopes.TOKEN_ALLOWANCE != 0) {
            _requestCallback(Scopes.UNICHAIN_SEPOLIA, allowanceManager, payload);
        }
        emit RevocationRequested(subject, attempt, originTxHash, scopes);
    }

    function _requestCallback(uint256 chainId, address recipient, bytes memory payload) private {
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: chainId, recipient: recipient, gasLimit: CALLBACK_GAS, payload: payload
            })
        );
    }
}
