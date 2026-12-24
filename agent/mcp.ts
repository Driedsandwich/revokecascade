import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { exposure, grantsOf, json, readConfig, revocations, subjectAddress } from "./reader.ts";

const server = new McpServer({ name: "revokecascade", version: "0.1.0" });
const tools = [
  { name: "grants_of", description: "Read a subject’s recorded scopes and observed destination permissions.", select: (report: Awaited<ReturnType<typeof grantsOf>>) => report },
  { name: "revocations", description: "Read the latest origin revocation attempt, reason, and destination acknowledgments.", select: revocations },
  { name: "exposure", description: "Read remaining, pending, and unverified RevokeCascade permissions for a wallet.", select: exposure },
] as const;

for (const tool of tools) {
  server.registerTool(
    tool.name,
    {
      description: tool.description,
      inputSchema: z.object({ subject: z.string().describe("The wallet address to check on both testnets.") }).strict(),
      annotations: { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true },
    },
    async ({ subject }) => {
      try {
        const address = subjectAddress(subject);
        const report = await grantsOf(readConfig(), address);
        return { content: [{ type: "text", text: json(tool.select(report), 2) }] };
      } catch (error) {
        const message = error instanceof Error ? error.message : "Could not read permissions.";
        return { isError: true, content: [{ type: "text", text: message }] };
      }
    },
  );
}

await server.connect(new StdioServerTransport());
