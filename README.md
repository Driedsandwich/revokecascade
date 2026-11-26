# RevokeCascade

RevokeCascade is a personal offboarding tool for the Reactive Network **Set It and Forget It** track. I record a delegate's permissions in a Base Sepolia Roster, then revoke that delegate once when an engagement ends or a key is compromised. Reactive fans the revocation out to a Base Sepolia vault and a Unichain Sepolia token allowance manager. The CLI and MCP server show which permissions still work, which destinations have acknowledged the revocation, and which checks remain unverified.

## Why Reactive

The Roster transaction records an intent on Base Sepolia. The Reactive subscription receives that event, tracks the delegate's scopes in the ReactVM, and emits one authenticated callback per destination. A cron job would need to poll and index origin events. An external keeper or bot would need a trusted signing path at each destination, plus continuous operation and funding. In this design the destination contracts accept permission changes through the official callback proxies and the deployer's RVM ID, so the owner can trigger the cascade without operating a watcher or maintaining signer keys on both destinations.

```mermaid
flowchart LR
    Owner[Owner] -->|grant or revoke| Roster["Roster · Base Sepolia"]
    Roster -->|Granted and Revoked| VM["CascadeReactive · Lasna ReactVM"]
    VM -->|Callback| BP[Base Sepolia proxy]
    VM -->|Callback| UP[Unichain Sepolia proxy]
    BP --> V[RoleVault]
    UP --> A[ManagedAllowance]
    C[CLI and MCP] -. read .-> Roster
    C -. read .-> V
    C -. read .-> A
```

## Permission lifecycle

| Scope | Destination | Permission |
| --- | --- | --- |
| 1 | Base Sepolia | Withdraw the vault's demo tokens as an operator. |
| 2 | Unichain Sepolia | Spend a finite allowance from the manager's demo-token balance via `transferFrom`. |

The Roster owner grants a scope with `grant(subject, scopeId)`. The `Granted` event includes the chain ID, contract and role. The Lasna instance subscribes to both exact event signatures from that Roster. The ReactVM instance stores the observed scope mask per subject and emits a grant callback that activates the destination permission. Repeating an origin grant can retry delivery. An already active destination grant leaves its remaining allowance intact.

The owner calls `revoke(subject, reason)` once to offboard the subject. The `Revoked` event carries the reason, a snapshot of the recorded scopes and the subject's attempt number. The snapshot covers grants whose origin events reach the ReactVM late. The ReactVM combines the snapshot and its mirror, then emits a `revoke` callback for each affected destination. Each callback requests 150,000 gas. A destination records its first revocation timestamp and the highest applied attempt, keeps the revocation permanent, and ignores late grants. The allowance manager sets the token allowance to zero in the same transaction.

A new origin attempt can retry delivery after a funding or callback failure. Duplicate ReactVM and destination deliveries for the same or an older attempt are idempotent. Delivery of each destination callback gives the per-destination safety guarantee. The CLI reports the interval between the Roster intent and destination acknowledgment as pending.

## Build and run locally

Use Linux amd64 with Forge and Node.js 22.18 or later. The bootstrap downloads the pinned native compiler to `.tools` and installs the official Reactive library at v0.1.1 with `forge install Reactive-Network/reactive-lib@v0.1.1 --no-git`. Its transitive forge-std checkout supplies the test and script utilities. Both dependencies stay outside the source archive.

```sh
mkdir -p .tmp
export TMPDIR="$PWD/.tmp"
./tools/bootstrap.sh
forge build --offline
forge test --offline -vv
npm ci --cache "$TMPDIR/npm-cache"
npm run typecheck
npm run build
npm run test:node
npm run --silent demo -- --dry-run
```

The demo command uses Foundry to exercise real contract code with a mock subscription service and callback proxies. It proves both operations succeed before the revocation and revert after the callbacks. Foundry assigns the block timestamps in this demo. Their difference is sample data for the display. The Node tests start a loopback JSON-RPC fixture and exercise the inspector and stdio tools.

The local Foundry call traces report the following gas for the first revocation of an active permission. The trace entries measure the contract calls. Public transaction gas also includes network and proxy overhead.

| Foundry trace | Gas |
| --- | ---: |
| ReactVM `react()` emitting both revocation callbacks | 41,142 |
| Base Sepolia vault `revoke()` | 12,653 |
| Unichain Sepolia allowance manager `revoke()` including token approval reset | 23,084 |

```sh
forge test --offline --match-contract RevocationGasTest -vvvv
```

## Testnet deployment

Set the process environment variables listed in [config/env.sample](config/env.sample). Use the same `DEPLOYER_PRIVATE_KEY` for the scripts on all three testnets. Its address owns the Roster and is the RVM ID that both destination contracts authorize. Prepare gas funds on Base Sepolia and Unichain Sepolia and lREACT on Lasna. The supplied chain IDs, callback proxies, Lasna RPC and testnet lREACT faucet addresses are in [config/chains.json](config/chains.json). Lasna subscriptions and debt settlement use the service address configured in the pinned library.

The following commands broadcast transactions when you run them. The scripts check the chain IDs and destination proxies during simulation.

1. Deploy the Base Sepolia vault and then the Unichain Sepolia allowance manager. Each deployment creates and funds a demo token. Set `VAULT_ADDRESS` and `ALLOWANCE_MANAGER_ADDRESS` to the app addresses returned by the scripts.

   ```sh
   forge script script/Deploy.s.sol:DeployBaseVault --rpc-url base_sepolia --broadcast
   forge script script/Deploy.s.sol:DeployUnichainAllowance --rpc-url unichain_sepolia --broadcast
   ```

2. Deploy the Roster on Base Sepolia and set `ROSTER_ADDRESS`.

   ```sh
   forge script script/Deploy.s.sol:DeployRoster --rpc-url base_sepolia --broadcast
   ```

3. Deploy the Reactive contract on Lasna with the same Roster and destination addresses. Set `CASCADE_REACTIVE_ADDRESS` to the returned Lasna contract address. This deployment registers both subscriptions using the library's default service.

   ```sh
   forge script script/Deploy.s.sol:DeployCascade --rpc-url lasna --broadcast
   ```

4. Set `VAULT_TOPUP_WEI`, `ALLOWANCE_TOPUP_WEI` and `REACTIVE_TOPUP_WEI` in the environment. Fund each contract before issuing grants. Each script tops up the contract's own native balance, then calls the library's `coverDebt()`, which pays the contract's full outstanding debt from that balance. With an existing debt, use a top-up that leaves enough balance for the full payment. An amount of zero uses the contract's current balance.

   ```sh
   forge script script/Deploy.s.sol:FundRevokeCascade --rpc-url base_sepolia --broadcast
   forge script script/Deploy.s.sol:FundRevokeCascade --rpc-url unichain_sepolia --broadcast
   forge script script/Deploy.s.sol:FundRevokeCascade --rpc-url lasna --broadcast
   ```

   Monitor and replenish balances as needed. If a revocation remains pending because of debt, settle the debt and resubmit `Roster.revoke(subject, reason)` to produce a new attempt. The resubmission uses the Roster owner key and Base Sepolia RPC from the environment.

## Demo and latency measurement

The local run is `npm run --silent demo -- --dry-run`. The [demo script](DEMO.md) describes what to show in the submission video.

After deploying and funding the contracts, use a fresh `DEMO_SUBJECT` address and run the following from the repo root. Only the Roster owner signs. Delegate operations are simulated with `eth_call` before and after revocation.

```sh
npm run --silent demo -- --broadcast > demo-result.json
```

The runner records both grant callbacks, submits one Roster revocation, and looks for each destination's `RevocationApplied` event filtered by subject and attempt. It reports the origin and destination transaction hashes, block numbers, Unix-second block timestamps, both origin-to-destination timestamp differences, and the absolute difference between the destination timestamps. Timestamps come from the receipt and event blocks. Independent chain clocks and one-second timestamp resolution affect the differences. The runner fails if both destinations and the two expected reverts cannot be verified.

Use the Lasna explorer from the chain config to capture the ReactVM transaction containing both `Callback` events. Retain the origin, ReactVM and destination transaction hashes, deployment addresses, public repo URL and video link for the submission. Public testnet deployment, subscriptions, callback delivery, debt settlement and latency remain unverified. The deployment addresses, transaction hashes and video require a live run.

## CLI and MCP for agents

Set `ROSTER_ADDRESS`, `BASE_SEPOLIA_RPC_URL` and `UNICHAIN_SEPOLIA_RPC_URL`. The read tools use these three values. After `npm run build`, invoke the CLI from the repository as follows. You can also use `npm link` to put the `revokecascade` command on your PATH.

```sh
npm exec --offline -- revokecascade who "$SUBJECT"
```

The CLI returns JSON with the roster record and per-destination state and reasons. A reported `revocation_pending` can still be exposed. A spent allowance has zero remaining even if the grant once succeeded. On a failed or inconsistent destination read, `unknown` means the exposure could not be verified. The response records the origin and destination block numbers used for its checks. Big integers are JSON strings.

Configure your MCP client to run `node /absolute/path/to/RevokeCascade/agent/mcp.ts` over stdio using the same three environment variables. The tools all accept `{ "subject": "0x…" }`.

| Tool | Result |
| --- | --- |
| `grants_of` | Recorded scopes and destination state, including any remaining allowance. |
| `revocations` | Latest Roster attempt and reason with the destination acknowledgments. |
| `exposure` | Known usable permissions, pending changes and scopes with unverified exposure. |

## Limits

- RevokeCascade manages the two integrated apps and the tokens held by the allowance manager. It can revoke a third-party approval only if the approval was made through a manager that owns the tokens. Clearing an EOA-owned token approval requires authorization from that EOA. External DeFi roles, delegations and approvals outside this integration are outside the inspector's coverage.
- Revocation is asynchronous. A delegate may transact before its destination callback lands, and an origin revocation cannot reverse transfers already made. The safety property applies to positive-value operations at each destination after that destination has applied the callback.
- Each callback trusts the configured proxy and the Reactive deployer's RVM ID. Keep control of the deployer and any ReactVM deployments using the same ID. The Roster is single-owner, the two routes are fixed, and a revoked address needs replacement by a new delegate address.
- Debt or delivery failure can leave a permission active. The owner can retry with a new Roster attempt after recovery. The reader reports the available destination state and marks unreadable scopes as unknown.
- The deployer, vault and allowance manager use testnet funds and demo tokens. Public network timing and billing behavior require live verification.
