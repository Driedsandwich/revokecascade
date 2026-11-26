#!/usr/bin/env node

import { grantsOf, json, readConfig, subjectAddress } from "./reader.ts";

const usage = "Usage: revokecascade who <address>";
const args = process.argv.slice(2);

if (args.length === 1 && (args[0] === "--help" || args[0] === "-h")) {
  console.log(usage);
} else if (args.length !== 2 || args[0] !== "who") {
  console.error(usage);
  process.exitCode = 2;
} else {
  try {
    const subject = subjectAddress(args[1]);
    console.log(json(await grantsOf(readConfig(), subject), 2));
  } catch (error) {
    console.error(error instanceof Error ? error.message : "Could not read grants.");
    process.exitCode = 1;
  }
}
