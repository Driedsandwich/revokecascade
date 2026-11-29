#!/usr/bin/env node

import { grantsOf, json, readConfig, subjectAddress } from "./reader.ts";
import { findAppliedLog } from "./deliveries.ts";

const usage = "Usage: revokecascade who <address> [--from-blocks <base-block> <unichain-block>]";
const args = process.argv.slice(2);
const withEvents = args.length === 5 && args[2] === "--from-blocks";

function blockNumber(value: string): bigint {
  if (!/^\d+$/.test(value)) throw new Error("Start blocks must be nonnegative decimal integers.");
  return BigInt(value);
}

if (args.length === 1 && (args[0] === "--help" || args[0] === "-h")) {
  console.log(usage);
} else if (args[0] !== "who" || (args.length !== 2 && !withEvents)) {
  console.error(usage);
  process.exitCode = 2;
} else {
  try {
    const subject = subjectAddress(args[1]);
    const config = readConfig();
    const starts = withEvents ? { base: blockNumber(args[3]), uni: blockNumber(args[4]) } : undefined;
    const report = await grantsOf(config, subject);
    let destinationEvents;
    if (starts) {
      const attempt = report.attempt === 0n ? undefined : report.attempt;
      destinationEvents = await Promise.all(report.grants.map(async (grant) => {
        const route = grant.scopeId === 1 ? "base" : "uni";
        const context = {
          scopeId: grant.scopeId, chainId: grant.chainId, target: grant.target,
          event: attempt === undefined ? "GrantApplied" : "RevocationApplied", attempt,
          fromBlock: starts[route], throughBlock: grant.blockNumber,
        };
        if (!grant.target || grant.blockNumber === undefined || starts[route] > grant.blockNumber) {
          return { ...context, status: "unavailable" };
        }
        try {
          const log = await findAppliedLog(config[route], grant.target, subject, starts[route], grant.blockNumber, attempt);
          return { ...context, status: log ? "found" : "not_found", ...log };
        } catch {
          return { ...context, status: "unavailable" };
        }
      }));
    }
    console.log(json({ ...report, destinationEvents }, 2));
  } catch (error) {
    console.error(error instanceof Error ? error.message : "Could not read grants.");
    process.exitCode = 1;
  }
}
