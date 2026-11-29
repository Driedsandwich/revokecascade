import { parseAbi, parseAbiItem } from "viem";

export const rosterAbi = parseAbi([
  "function owner() view returns (address)",
  "function entries(address subject) view returns (uint8 scopes, uint64 attempt, bytes32 reason)",
  "function scope(uint8 scopeId) view returns ((uint256 chainId, address target, bytes32 role))",
  "function grant(address subject, uint8 scopeId)",
  "function revoke(address subject, bytes32 reason)",
  "event Revoked(address indexed subject, bytes32 indexed reason, uint8 scopes, uint64 attempt)",
]);

export const permissionAbi = parseAbi([
  "function permissions(address subject) view returns (uint8 state, uint64 revokedAt, uint64 lastAttempt)",
  "function asset() view returns (address)",
  "function allowanceOf(address subject) view returns (uint256)",
  "function withdraw(address recipient, uint256 amount)",
  "error OperatorOnly()",
]);

export const tokenAbi = parseAbi([
  "function transferFrom(address owner, address recipient, uint256 amount) returns (bool)",
  "error InsufficientAllowance()",
]);

export const grantApplied = parseAbiItem("event GrantApplied(address indexed subject)");
export const revocationApplied = parseAbiItem(
  "event RevocationApplied(address indexed subject, uint64 indexed attempt, uint64 revokedAt)",
);
export const revocationRequested = parseAbiItem(
  "event RevocationRequested(address indexed subject, uint64 indexed attempt, bytes32 indexed originTxHash, uint8 scopes)",
);
