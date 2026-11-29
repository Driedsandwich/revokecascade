import { type Address, type Hash, type Log, type PublicClient } from "viem";
import { grantApplied, revocationApplied, revocationRequested } from "./contracts.ts";

type ObservedLog = { blockHash: Hash; blockNumber: bigint; txHash: Hash };
type RpcLog = Pick<Log, "blockHash" | "blockNumber" | "transactionHash" | "removed">;

async function findLog(
  fromBlock: bigint,
  head: bigint,
  deadline: number,
  getLogs: (fromBlock: bigint, toBlock: bigint) => Promise<RpcLog[]>,
): Promise<ObservedLog | null> {
  while (fromBlock <= head && Date.now() < deadline) {
    const toBlock = fromBlock + 499n < head ? fromBlock + 499n : head;
    const logs = await getLogs(fromBlock, toBlock);
    for (const log of logs) {
      if (log.blockHash && log.blockNumber !== null && log.transactionHash && !log.removed) {
        return { blockHash: log.blockHash, blockNumber: log.blockNumber, txHash: log.transactionHash };
      }
    }
    fromBlock = toBlock + 1n;
  }
  return null;
}

export function findAppliedLog(
  client: PublicClient,
  target: Address,
  subject: Address,
  fromBlock: bigint,
  head: bigint,
  attempt?: bigint,
  deadline = Infinity,
) {
  return findLog(fromBlock, head, deadline, (fromBlock, toBlock) => {
    const logs = attempt === undefined
      ? client.getLogs({ address: target, event: grantApplied, args: { subject }, fromBlock, toBlock, strict: true })
      : client.getLogs({
        address: target, event: revocationApplied, args: { subject, attempt }, fromBlock, toBlock, strict: true,
      });
    return logs;
  });
}

export function findRevocationRequestLog(
  client: PublicClient,
  reactive: Address,
  subject: Address,
  attempt: bigint,
  originTxHash: Hash,
  fromBlock: bigint,
  head: bigint,
  deadline = Infinity,
) {
  return findLog(fromBlock, head, deadline, (fromBlock, toBlock) => {
    const logs = client.getLogs({
      address: reactive, event: revocationRequested, args: { subject, attempt, originTxHash }, fromBlock, toBlock, strict: true,
    });
    return logs;
  });
}
