import { spawnSync } from "node:child_process";
import { mkdirSync } from "node:fs";
import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import {
  type Address, type Hash, type Hex, type PublicClient,
  BaseError, ContractFunctionRevertedError, createWalletClient, getAddress,
  http, parseEventLogs, stringToHex,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";
import chains from "../config/chains.json" with { type: "json" };
import { permissionAbi, rosterAbi, tokenAbi } from "../agent/contracts.ts";
import { findAppliedLog, findRevocationRequestLog } from "../agent/deliveries.ts";
import { checkChain, grantsOf, json, readConfig, requiredEnv, rpcClient, subjectAddress } from "../agent/reader.ts";

const timeoutMs = 180_000;
const amount = 1n;
const reason = stringToHex("demo: engagement ended", { size: 32 });

async function waitForLog(
  client: PublicClient,
  fromBlock: bigint,
  description: string,
  find: (fromBlock: bigint, head: bigint, deadline: number) => ReturnType<typeof findAppliedLog>,
) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const head = await client.getBlockNumber({ cacheTime: 0 });
    const found = await find(fromBlock, head, deadline);
    if (found) {
      const block = await client.getBlock({ blockHash: found.blockHash });
      return { txHash: found.txHash, blockNumber: found.blockNumber, timestamp: block.timestamp };
    }
    if (fromBlock <= head) fromBlock = head + 1n;
    await delay(1_000);
  }
  throw new Error(`Timed out waiting for ${description}.`);
}

function waitForApplied(client: PublicClient, target: Address, subject: Address, fromBlock: bigint, attempt?: bigint) {
  return waitForLog(client, fromBlock, `the destination event at ${target}`, (start, head, deadline) =>
    findAppliedLog(client, target, subject, start, head, attempt, deadline));
}

async function startLasnaWatch() {
  const url = process.env.LASNA_RPC_URL?.trim();
  const address = process.env.CASCADE_REACTIVE_ADDRESS?.trim();
  if (!url && !address) return null;
  try {
    if (!url || !address) throw new Error("Both Lasna settings are required.");
    const client = rpcClient(url);
    const reactive = subjectAddress(address);
    await checkChain(client, chains.reactive.chainId);
    const fromBlock = await client.getBlockNumber({ cacheTime: 0 });
    return { client, reactive, fromBlock };
  } catch {
    console.error("Could not start Lasna telemetry. Check LASNA_RPC_URL and CASCADE_REACTIVE_ADDRESS.");
    return null;
  }
}

async function confirmRevert(simulation: () => Promise<unknown>, expected: string) {
  try {
    await simulation();
  } catch (error) {
    if (error instanceof BaseError) {
      const cause = error.walk((candidate) => candidate instanceof ContractFunctionRevertedError);
      if (cause instanceof ContractFunctionRevertedError && cause.data?.errorName === expected) return;
    }
    throw new Error(`Simulation did not produce the expected ${expected} revert.`);
  }
  throw new Error(`Operation still succeeds. Expected ${expected}.`);
}

async function runLive() {
  const config = readConfig();
  const { base, uni, roster } = config;
  const subject = subjectAddress(requiredEnv("DEMO_SUBJECT"));
  const key = requiredEnv("DEPLOYER_PRIVATE_KEY");
  if (!/^0x[0-9a-fA-F]{64}$/.test(key)) throw new Error("DEPLOYER_PRIVATE_KEY must be a 0x-prefixed private key.");
  let account;
  try {
    account = privateKeyToAccount(key as Hex);
  } catch {
    throw new Error("DEPLOYER_PRIVATE_KEY is invalid.");
  }
  await Promise.all([
    checkChain(base, chains.destinations.baseSepolia.chainId),
    checkChain(uni, chains.destinations.unichainSepolia.chainId),
  ]);

  const [owner, vaultScope, managerScope, before] = await Promise.all([
    base.readContract({ address: roster, abi: rosterAbi, functionName: "owner" }),
    base.readContract({ address: roster, abi: rosterAbi, functionName: "scope", args: [1] }),
    base.readContract({ address: roster, abi: rosterAbi, functionName: "scope", args: [2] }),
    grantsOf(config, subject),
  ]);
  if (getAddress(owner) !== account.address) throw new Error("DEPLOYER_PRIVATE_KEY must belong to the Roster owner.");
  if (subject === account.address) throw new Error("DEMO_SUBJECT must differ from the Roster owner.");
  if (before.grants.length !== 0 || before.attempt !== 0n) throw new Error("Use a fresh DEMO_SUBJECT for this run.");
  if (vaultScope.chainId !== BigInt(chains.destinations.baseSepolia.chainId)
    || managerScope.chainId !== BigInt(chains.destinations.unichainSepolia.chainId)) {
    throw new Error("Roster scope chain IDs differ from the deployment configuration.");
  }
  const vault = subjectAddress(vaultScope.target);
  const manager = subjectAddress(managerScope.target);
  const asset = await uni.readContract({ address: manager, abi: permissionAbi, functionName: "asset" });
  const wallet = createWalletClient({ account, transport: http(requiredEnv("BASE_SEPOLIA_RPC_URL")) });

  async function successfulOrigin(hash: Hash) {
    const receipt = await base.waitForTransactionReceipt({ hash, confirmations: 1, timeout: timeoutMs });
    if (receipt.status !== "success") throw new Error(`Origin transaction reverted: ${hash}`);
    return receipt;
  }

  const routes = [
    { scope: 1, client: base, target: vault },
    { scope: 2, client: uni, target: manager },
  ] as const;
  const grants = [];
  for (const { scope, client, target } of routes) {
    const fromBlock = await client.getBlockNumber({ cacheTime: 0 });
    const txHash = await wallet.writeContract({
      chain: null, address: roster, abi: rosterAbi, functionName: "grant", args: [subject, scope],
    });
    console.error(`Sent Roster grant for scope ${scope}: ${txHash}`);
    await successfulOrigin(txHash);
    grants.push({ scope, txHash, applied: await waitForApplied(client, target, subject, fromBlock) });
  }

  const withdraw = () => base.simulateContract({
    account: subject, address: vault, abi: permissionAbi, functionName: "withdraw", args: [subject, amount],
  });
  const spend = () => uni.simulateContract({
    account: subject, address: asset, abi: tokenAbi, functionName: "transferFrom", args: [manager, subject, amount],
  });
  const [, spendBefore] = await Promise.all([withdraw(), spend()]);
  if (!spendBefore.result) throw new Error("The token transfer simulation did not succeed before revocation.");

  const [baseStart, uniStart, lasna] = await Promise.all([
    base.getBlockNumber({ cacheTime: 0 }), uni.getBlockNumber({ cacheTime: 0 }),
    startLasnaWatch(),
  ]);
  const txHash = await wallet.writeContract({
    chain: null, address: roster, abi: rosterAbi, functionName: "revoke", args: [subject, reason],
  });
  console.error(`Sent Roster revocation: ${txHash}`);
  const receipt = await successfulOrigin(txHash);
  const log = parseEventLogs({ abi: rosterAbi, eventName: "Revoked", logs: receipt.logs })
    .find((entry) => getAddress(entry.address) === roster && getAddress(entry.args.subject) === subject);
  if (!log || log.args.scopes !== 3 || log.args.attempt !== 1n) throw new Error("Unexpected Roster revocation receipt.");
  const block = await base.getBlock({ blockHash: receipt.blockHash });
  const origin = { txHash, blockNumber: block.number, timestamp: block.timestamp, attempt: log.args.attempt };

  const { attempt } = origin;
  const lasnaRequest = lasna
    ? waitForLog(lasna.client, lasna.fromBlock, "the Lasna revocation request", (start, head, deadline) =>
      findRevocationRequestLog(lasna.client, lasna.reactive, subject, attempt, txHash, start, head, deadline))
      .catch(() => {
        console.error("Could not verify the Lasna revocation request.");
        return null;
      })
    : Promise.resolve(null);
  const [[baseResult, uniResult], lasnaObserved] = await Promise.all([
    Promise.allSettled([
      waitForApplied(base, vault, subject, baseStart, attempt),
      waitForApplied(uni, manager, subject, uniStart, attempt),
    ]),
    lasnaRequest,
  ]);
  if (baseResult.status === "rejected" || uniResult.status === "rejected") {
    console.log(json({
      subject, grants, origin, lasna: lasnaObserved, evidence: "destination_events",
      baseSepolia: baseResult.status === "fulfilled" ? baseResult.value : null,
      unichainSepolia: uniResult.status === "fulfilled" ? uniResult.value : null,
      state: await grantsOf(config, subject).catch(() => null),
    }, 2));
    throw new Error("Could not verify both revocation callbacks.");
  }

  const baseApplied = baseResult.value;
  const uniApplied = uniResult.value;
  const report = await grantsOf(config, subject);
  if (report.grants.length !== 2 || report.grants.some((grant) => grant.status !== "revoked")) {
    throw new Error("Destination reads do not confirm both revocations.");
  }
  await Promise.all([confirmRevert(withdraw, "OperatorOnly"), confirmRevert(spend, "InsufficientAllowance")]);
  const skew = uniApplied.timestamp - baseApplied.timestamp;
  console.log(json({
    subject, grants, simulationsBefore: "both succeeded", origin, lasna: lasnaObserved, evidence: "destination_events",
    baseSepolia: { ...baseApplied, secondsAfterOrigin: baseApplied.timestamp - origin.timestamp },
    unichainSepolia: { ...uniApplied, secondsAfterOrigin: uniApplied.timestamp - origin.timestamp },
    destinationTimestampDifferenceSeconds: skew < 0n ? -skew : skew,
    simulationsAfter: "both reverted", state: report,
  }, 2));
}

const args = process.argv.slice(2);
if (args.length === 1 && args[0] === "--dry-run") {
  const tmpdir = resolve(".tmp");
  mkdirSync(tmpdir, { recursive: true });
  const solc = process.env.REVOKECASCADE_SOLC?.trim();
  const compiler = solc ? ["--use", solc, "--offline"] : [];
  const result = spawnSync("forge", ["test", ...compiler, "--color", "never", "--match-test", "testDryRunDemo", "-vv"], {
    stdio: "inherit",
    env: { ...process.env, TMPDIR: tmpdir },
  });
  if (result.error) console.error("Could not run Forge. Make sure it is on PATH.");
  process.exitCode = result.status ?? 1;
} else if (args.length === 1 && args[0] === "--broadcast") {
  try {
    await runLive();
  } catch (error) {
    // Viem errors may embed private RPC URLs. Keep transport details out of terminal output.
    console.error(error instanceof Error && !(error instanceof BaseError) ? error.message : "Demo RPC or transaction failed.");
    process.exitCode = 1;
  }
} else {
  console.error("Usage: npm run demo -- --dry-run | --broadcast");
  process.exitCode = 2;
}
