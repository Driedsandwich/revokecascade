// SPDX-License-Identifier: MIT
pragma solidity 0.8.29;

library Scopes {
    uint256 internal constant BASE_SEPOLIA = 84532;
    uint256 internal constant UNICHAIN_SEPOLIA = 1301;
    uint8 internal constant VAULT_OPERATOR = 1;
    uint8 internal constant TOKEN_ALLOWANCE = 2;
    uint8 internal constant ALL = VAULT_OPERATOR | TOKEN_ALLOWANCE;

    bytes32 internal constant OPERATOR_ROLE = keccak256("VAULT_OPERATOR");
    bytes32 internal constant ALLOWANCE_ROLE = keccak256("TOKEN_ALLOWANCE");

    struct Scope {
        uint256 chainId;
        address target;
        bytes32 role;
    }

    function vault(address target) internal pure returns (Scope memory) {
        return Scope(BASE_SEPOLIA, target, OPERATOR_ROLE);
    }

    function allowance(address target) internal pure returns (Scope memory) {
        return Scope(UNICHAIN_SEPOLIA, target, ALLOWANCE_ROLE);
    }
}
