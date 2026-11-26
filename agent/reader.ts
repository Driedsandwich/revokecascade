import {
  type Address,
  type Hex,
  type PublicClient,
  createPublicClient,
  getAddress,
  http,
  isAddress,
  keccak256,
  stringToHex,
  zeroAddress,
} from "viem";
import chains from "../config/chains.json" with { type: "json" };
import { permissionAbi, rosterAbi } from "./contracts.ts";

const base = chains.destinations.baseSepolia.chainId;
const uni = chains.destinations.unichainSepolia.chainId;
const scopes = [
  { id: 1, chainId: base, role: "VAULT_OPERATOR" },
  { id: 2, chainId: uni, role: "TOKEN_ALLOWANCE" },
] as const;

type Status = "active" | "grant_pending" | "allowance_spent" | "revocation_pending" | "revoked" | "unknown";

type ScopeCheck = {
  scopeId: number;
  chainId: number;
  role: string;
  target: Address | null;
  status: Status;
  reason: string;
  exposed: boolean | null;
  blockNumber?: bigint;
  lastAppliedAttempt?: bigint;
  revokedAt?: bigint | null;
  allowance?: bigint;
};

export function requiredEnv(name: string): string {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`Set ${name} in the process environment.`);
  return value;
}

export function subjectAddress(value: string): Address {
  if (!isAddress(value) || value.toLowerCase() === zeroAddress) {
    throw new Error("Subject must be a valid nonzero EVM address.");
  }
  return getAddress(value);
}

export function rpcClient(url: string): PublicClient {
  return createPublicClient({ transport: http(url, { retryCount: 1, timeout: 8_000 }) });
}

export function chainClients() {
  return {
    base: rpcClient(requiredEnv("BASE_SEPOLIA_RPC_URL")),
    uni: rpcClient(requiredEnv("UNICHAIN_SEPOLIA_RPC_URL")),
  };
}

export function readConfig() {
  return { ...chainClients(), roster: subjectAddress(requiredEnv("ROSTER_ADDRESS")) };
}

export function json(value: unknown, space?: number): string {
  return JSON.stringify(value, (_, item: unknown) => typeof item === "bigint" ? item.toString() : item, space);
}

export async function checkChain(client: PublicClient, chainId: number) {
  if (await client.getChainId() !== chainId) throw new Error(`Expected testnet chain ID ${chainId}.`);
}

async function checkScope(
  id: (typeof scopes)[number],
  address: Address,
  subject: Address,
  originAttempt: bigint,
  client: PublicClient,
): Promise<ScopeCheck> {
  const route = { scopeId: id.id, chainId: id.chainId, role: id.role, target: address };
  try {
    await checkChain(client, id.chainId);
    const blockNumber = await client.getBlockNumber({ cacheTime: 0 });
    const [state, revokedAt, lastAppliedAttempt] = await client.readContract({
      address, abi: permissionAbi, functionName: "permissions", args: [subject], blockNumber,
    });
    const allowance = id.id === 2
      ? await client.readContract({
        address, abi: permissionAbi, functionName: "allowanceOf", args: [subject], blockNumber,
      })
      : undefined;
    const observed = { ...route, blockNumber, lastAppliedAttempt, revokedAt: state === 2 ? revokedAt : null, allowance };

    if (![0, 1, 2].includes(state) || (state !== 2 && lastAppliedAttempt !== 0n)
      || (state === 2 && (lastAppliedAttempt === 0n || lastAppliedAttempt > originAttempt))
      || (state !== 1 && allowance !== undefined && allowance !== 0n)) {
      return { ...observed, status: "unknown", exposed: null, reason: "Destination and origin observations disagree." };
    }
    if (state === 2) {
      return { ...observed, status: "revoked", exposed: false, reason: "Destination recorded a revocation." };
    }
    const exposed = state === 1 && allowance !== 0n;
    if (originAttempt !== 0n) {
      return {
        ...observed, status: "revocation_pending", exposed,
        reason: exposed ? "Roster revoked the subject, but permission remains usable here."
          : "Roster revoked the subject, but this destination has no revocation record yet.",
      };
    }
    if (state === 0) {
      return { ...observed, status: "grant_pending", exposed, reason: "Roster granted the scope, but the destination has not applied it." };
    }
    if (!exposed) {
      return { ...observed, status: "allowance_spent", exposed, reason: "The grant was applied and its remaining allowance is zero." };
    }
    return { ...observed, status: "active", exposed, reason: "Destination has an active permission." };
  } catch {
    return {
      ...route, status: "unknown", exposed: null,
      reason: "Could not verify the destination RPC, chain ID, or contract state.",
    };
  }
}

export async function grantsOf(config: ReturnType<typeof readConfig>, subject: Address) {
  const { base: baseClient, uni: uniClient, roster } = config;
  let originBlock: bigint;
  let mask: number;
  let attempt: bigint;
  let reason: Hex;
  try {
    await checkChain(baseClient, base);
    originBlock = await baseClient.getBlockNumber({ cacheTime: 0 });
    [mask, attempt, reason] = await baseClient.readContract({
      address: roster, abi: rosterAbi, functionName: "entries", args: [subject], blockNumber: originBlock,
    });
    if (mask > 3 || (mask === 0 && attempt !== 0n)) throw new Error("Inconsistent Roster state.");
  } catch {
    throw new Error("Could not verify the Base Sepolia RPC, chain ID, or Roster state.");
  }

  const grants = await Promise.all(scopes.filter(({ id }) => (mask & id) !== 0).map(async (item): Promise<ScopeCheck> => {
    try {
      const scope = await baseClient.readContract({
        address: roster, abi: rosterAbi, functionName: "scope", args: [item.id], blockNumber: originBlock,
      });
      if (scope.chainId !== BigInt(item.chainId) || scope.target === zeroAddress
        || scope.role !== keccak256(stringToHex(item.role))) throw new Error("Unexpected Roster scope.");
      return await checkScope(item, scope.target, subject, attempt, item.id === 1 ? baseClient : uniClient);
    } catch {
      return {
        scopeId: item.id, chainId: item.chainId, role: item.role, target: null,
        status: "unknown", exposed: null, reason: "Could not verify the Roster scope configuration.",
      };
    }
  }));

  return { subject, roster, originChainId: base, originBlock, attempt, reason: attempt === 0n ? null : reason, grants };
}

export function revocations(report: Awaited<ReturnType<typeof grantsOf>>) {
  return {
    subject: report.subject,
    roster: report.roster,
    originChainId: report.originChainId,
    originBlock: report.originBlock,
    latestAttempt: report.attempt,
    reason: report.reason,
    destinations: report.attempt === 0n ? [] : report.grants,
  };
}

export function exposure(report: Awaited<ReturnType<typeof grantsOf>>) {
  const { grants, subject, roster, originChainId, originBlock } = report;
  return {
    subject, roster, originChainId, originBlock,
    knownExposed: grants.filter((grant) => grant.exposed === true),
    unknown: grants.filter((grant) => grant.exposed === null),
    pending: grants.filter((grant) => grant.status === "grant_pending" || grant.status === "revocation_pending"),
    observedScopes: grants.length,
  };
}
