import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { createServer } from "node:http";
import { test } from "node:test";
import { promisify } from "node:util";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { type Address, type Hex, decodeFunctionData, encodeFunctionResult, keccak256, stringToHex, zeroHash } from "viem";
import { permissionAbi, rosterAbi } from "./contracts.ts";
import { exposure, grantsOf, rpcClient, subjectAddress } from "./reader.ts";

const roster = "0x1111111111111111111111111111111111111111";
const vault = "0x2222222222222222222222222222222222222222";
const manager = "0x3333333333333333333333333333333333333333";
const mixed = "0x4444444444444444444444444444444444444444";
const pending = "0x5555555555555555555555555555555555555555";
const unknown = "0x6666666666666666666666666666666666666666";
const reason = stringToHex("done", { size: 32 });

function fixtureCall(chain: number, to: Address, data: Hex): Hex {
  if (to === roster && chain === 84532) {
    const call = decodeFunctionData({ abi: rosterAbi, data });
    if (call.functionName === "entries") {
      const subject = call.args[0];
      const attempt = subject === pending ? 0n : 1n;
      return encodeFunctionResult({
        abi: rosterAbi, functionName: "entries", result: [3, attempt, attempt === 0n ? zeroHash : reason],
      });
    }
    if (call.functionName === "scope") {
      const isVault = call.args[0] === 1;
      return encodeFunctionResult({
        abi: rosterAbi, functionName: "scope",
        result: {
          chainId: isVault ? 84532n : 1301n, target: isVault ? vault : manager,
          role: keccak256(stringToHex(isVault ? "VAULT_OPERATOR" : "TOKEN_ALLOWANCE")),
        },
      });
    }
  }
  if ((to === vault && chain === 84532) || (to === manager && chain === 1301)) {
    const call = decodeFunctionData({ abi: permissionAbi, data });
    if (call.functionName === "permissions") {
      const subject = call.args[0];
      if (subject === unknown && to === manager) throw new Error("Destination RPC unavailable");
      const revoked = to === vault && subject !== pending;
      const state = revoked ? 2 : to === vault ? 0 : 1;
      return encodeFunctionResult({
        abi: permissionAbi, functionName: "permissions", result: [state, revoked ? 100n : 0n, revoked ? 1n : 0n],
      });
    }
    if (call.functionName === "allowanceOf") {
      return encodeFunctionResult({
        abi: permissionAbi, functionName: "allowanceOf", result: call.args[0] === pending ? 0n : 7n,
      });
    }
  }
  throw new Error("Unexpected fixture call");
}

async function withRpcFixture(run: (config: { baseUrl: string; uniUrl: string }) => Promise<void>) {
  const unexpected: string[] = [];
  const server = createServer(async (request, response) => {
    let input = "";
    for await (const chunk of request) input += chunk;
    const { id, method, params } = JSON.parse(input);
    const chain = request.url === "/base" ? 84532 : 1301;
    try {
      let result: Hex;
      if (method === "eth_chainId") result = `0x${chain.toString(16)}`;
      else if (method === "eth_blockNumber") result = "0x81";
      else if (method === "eth_call") {
        const [{ to, data }, block] = params;
        assert.equal(block, "0x81");
        result = fixtureCall(chain, to, data);
      } else {
        throw new Error(`Unexpected RPC method ${method}`);
      }
      response.end(JSON.stringify({ jsonrpc: "2.0", id, result }));
    } catch (error) {
      const message = error instanceof Error ? error.message : "unknown fixture failure";
      if (message !== "Destination RPC unavailable") unexpected.push(message);
      response.end(JSON.stringify({ jsonrpc: "2.0", id, error: { code: -32000, message } }));
    }
  });

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });
  try {
    const address = server.address();
    assert(address && typeof address !== "string");
    const origin = `http://127.0.0.1:${address.port}`;
    await run({ baseUrl: `${origin}/base`, uniUrl: `${origin}/uni` });
    assert.deepEqual(unexpected, []);
  } finally {
    await new Promise<void>((resolve, reject) => server.close((error) => error ? reject(error) : resolve()));
  }
}

test("reader distinguishes applied, active, pending, spent, and unverified permissions", async () => {
  await withRpcFixture(async ({ baseUrl, uniUrl }) => {
    const config = { base: rpcClient(baseUrl), uni: rpcClient(uniUrl), roster };
    const first = await grantsOf(config, mixed);
    assert.deepEqual(first.grants.map((scope) => scope.status), ["revoked", "revocation_pending"]);
    assert.equal(first.grants[1].allowance, 7n);
    assert.equal(exposure(first).knownExposed.length, 1);
    assert.equal(exposure(first).pending.length, 1);
    assert.deepEqual((await grantsOf(config, pending)).grants.map((scope) => scope.status), ["grant_pending", "allowance_spent"]);
    const uncertain = await grantsOf(config, unknown);
    assert.equal(uncertain.grants[1].exposed, null);
    assert.equal(exposure(uncertain).unknown.length, 1);
    assert.throws(() => subjectAddress("0x0000000000000000000000000000000000000000"));
  });
});

test("CLI and all read-only MCP tools run end to end against simulated RPC", async () => {
  await withRpcFixture(async ({ baseUrl, uniUrl }) => {
    const env = { ROSTER_ADDRESS: roster, BASE_SEPOLIA_RPC_URL: baseUrl, UNICHAIN_SEPOLIA_RPC_URL: uniUrl };
    const cli = await promisify(execFile)(process.execPath, ["agent/cli.ts", "who", mixed], { env });
    assert.equal(cli.stderr, "");
    assert.equal(JSON.parse(cli.stdout).grants[0].status, "revoked");

    const client = new Client({ name: "revokecascade-test", version: "0.1.0" });
    try {
      await client.connect(new StdioClientTransport({ command: process.execPath, args: ["agent/mcp.ts"], env }));
      const { tools } = await client.listTools();
      assert.deepEqual(tools.map((tool) => tool.name).sort(), ["exposure", "grants_of", "revocations"]);
      assert(tools.every((tool) => tool.annotations?.readOnlyHint));
      for (const { name } of tools) {
        const result = await client.callTool({ name, arguments: { subject: mixed } });
        assert.equal(result.isError, undefined);
        assert(Array.isArray(result.content) && result.content[0]?.type === "text");
        const report = JSON.parse(result.content[0].text);
        if (name === "grants_of") assert.equal(report.grants[0].status, "revoked");
        if (name === "revocations") assert.equal(report.latestAttempt, "1");
        if (name === "exposure") assert.equal(report.knownExposed.length, 1);
      }
    } finally {
      await client.close();
    }
  });
});
