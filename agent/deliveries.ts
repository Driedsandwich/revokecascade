import { type Address, type PublicClient } from "viem";
import { grantApplied, revocationApplied } from "./contracts.ts";

export async function findAppliedLog(
  client: PublicClient,
  target: Address,
  subject: Address,
  fromBlock: bigint,
  head: bigint,
  attempt?: bigint,
  deadline = Infinity,
) {
  while (fromBlock <= head && Date.now() < deadline) {
    const toBlock = fromBlock + 499n < head ? fromBlock + 499n : head;
    const logs = attempt === undefined
      ? await client.getLogs({ address: target, event: grantApplied, args: { subject }, fromBlock, toBlock, strict: true })
      : await client.getLogs({
        address: target, event: revocationApplied, args: { subject, attempt }, fromBlock, toBlock, strict: true,
      });
    for (const log of logs) {
      if (log.blockHash && log.blockNumber !== null && log.transactionHash && !log.removed) {
        return { blockHash: log.blockHash, blockNumber: log.blockNumber, txHash: log.transactionHash };
      }
    }
    fromBlock = toBlock + 1n;
  }
  return null;
}
