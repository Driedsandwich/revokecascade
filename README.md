# RevokeCascade

RevokeCascade is a personal offboarding tool for the Reactive Network **Set It and Forget It** track. I record a delegate's permissions in a Base Sepolia Roster, then revoke that delegate once when an engagement ends or a key is compromised. Reactive fans the revocation out to a Base Sepolia vault and a Unichain Sepolia token allowance manager. The CLI and MCP server show which permissions still work, which destinations have acknowledged the revocation, and which checks remain unverified.

## Testnet run

One run on 2026-11-29 UTC on Base Sepolia, Unichain Sepolia and Reactive Lasna. A delegate was granted a vault role on Base Sepolia and a token allowance on Unichain Sepolia, and the delegate's simulated vault withdrawal and token spend both succeeded. The owner then called `Roster.revoke` once (attempt 1). Lasna requested the revocation and both destinations recorded it: the Base Sepolia vault 1 s and the Unichain Sepolia allowance manager 3 s after the origin block timestamp, 2 s apart from each other. Both of those simulations reverted afterwards, and the state read reports both scopes revoked with a zero allowance.

| Step | Chain | Transaction |
| --- | --- | --- |
| `Roster.revoke` (attempt 1) | Base Sepolia | `0xc93c3674…7d58` |
| Lasna reaction | Lasna | `0xe1102aa4…f7d4` |
| Revocation applied at the vault | Base Sepolia | `0x2fbf1f50…4c06` |
| Revocation applied at the allowance manager | Unichain Sepolia | `0xe7f0313e…49a1` |

Block timestamps have one-second resolution and the chains keep independent clocks; this is one run, not a distribution. The record lists some later block numbers in its state read than in the transaction entries, and `deployments/DEMO_RUN_2026-11-30.md` gives both with their JSON paths.

Records: [`deployments/DEMO_RUN_2026-11-30.md`](deployments/DEMO_RUN_2026-11-30.md) (addresses, full hashes, timestamps), [`deployments/demo-result-2026-11-30.json`](deployments/demo-result-2026-11-30.json) (demo runner output) and [`deployments/lasna-omni.json`](deployments/lasna-omni.json) (deployment transactions).

Demo video: https://youtu.be/gxfftHOi4HM

## Why Reactive

The Roster transaction records an intent on Base Sepolia. The Omni system contract delivers that event to CascadeReactive on Lasna. CascadeReactive tracks the delegate's scopes and requests one authenticated callback per affected destination. A cron job would need to poll and index origin events. An external keeper or bot would need a trusted signing path at each destination, plus continuous operation and funding. In this design the destination contracts accept permission changes through the official callback proxies and the deployed CascadeReactive contract address, so the owner can trigger the cascade without operating a watcher or maintaining signer keys on both destinations.

```mermaid
flowchart LR
    Owner[Owner] -->|grant or revoke| Roster["Roster · Base Sepolia"]
    Roster -->|Granted and Revoked| RC["CascadeReactive · Lasna Omni"]
    RC -->|Callback request| BP[Base Sepolia proxy]
    RC -->|Callback request| UP[Unichain Sepolia proxy]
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

The Roster owner grants a scope with `grant(subject, scopeId)`. The `Granted` event includes the chain ID, contract and role. CascadeReactive subscribes to both event signatures from that Roster. It stores the observed scope mask per subject and requests a grant callback to activate the destination permission. Repeating an origin grant can retry delivery. An already active destination grant leaves its remaining allowance intact.

The owner calls `revoke(subject, reason)` once to offboard the subject. The `Revoked` event carries the reason, a snapshot of the recorded scopes and the subject's attempt number. The snapshot covers grants whose origin events reach Lasna late. CascadeReactive combines the snapshot with its mirror, then requests a `revoke` callback for each affected destination through `requestCallbackV_1_0`. Grant and revoke callbacks each request a limit of 1,000,000 gas. The destination receives the remaining gas budget after proxy overhead, and billing is based on gas consumed during execution. A destination records its first revocation timestamp and the highest applied attempt, keeps the revocation permanent, and ignores late grants. The allowance manager sets the token allowance to zero in the same transaction.

A new origin attempt can retry delivery after a funding or callback failure. Duplicate revocation deliveries on Lasna and at the destinations for the same or an older attempt are idempotent. Delivery of each destination callback gives the per-destination safety guarantee. The CLI reports the interval between the Roster intent and destination acknowledgment as pending.

## Build and run locally

Use Forge and Node.js 22.18 or later. The bootstrap installs reactive-lib-omni v0.1.0 with its pinned forge-std submodule. Foundry selects Solidity 0.8.29 for the current platform on the first build.

```sh
mkdir -p .tmp
export TMPDIR="$PWD/.tmp"
./tools/bootstrap.sh
forge build
forge test -vv
npm ci --cache "$TMPDIR/npm-cache"
npm run typecheck
npm run build
npm run test:node
npm run --silent demo -- --dry-run
```

On Linux amd64 with a read-only home directory, download and verify the pinned compiler into the ignored `.tools` directory. Use that binary for both the tests and demo rehearsal.

```sh
./tools/bootstrap.sh --linux-solc
forge test --offline --use .tools/solc-0.8.29 -vv
REVOKECASCADE_SOLC=.tools/solc-0.8.29 npm run --silent demo -- --dry-run
```

The local demo exercises the contracts with a mock Omni system at `0x8888888888888888888888888888888888888888` and mock callback proxies. It checks that both operations succeed before revocation and revert after delivery. Foundry assigns the sample block timestamps, which are used to illustrate the report. The mock proxy deducts a configurable fixed gas allowance for overhead and calls `pay()` after successful delivery. The Node tests start a loopback JSON-RPC fixture and exercise the inspector and stdio tools.

The local Foundry traces measure the first grant, the first revocation of an active permission, and the Lasna call that requests both revoke callbacks. The `react()` value includes the mock system's callback storage writes. The destination values cover the named contract calls. Public transaction gas depends on the system contract, the destination proxies and network overhead.

| Foundry trace | Gas |
| --- | ---: |
| Lasna `react()` requesting both revocation callbacks | 294,566 |
| Base Sepolia vault `grant()` | 24,170 |
| Unichain Sepolia allowance manager `grant()` including token approval | 51,721 |
| Base Sepolia vault `revoke()` | 8,343 |
| Unichain Sepolia allowance manager `revoke()` including token approval reset | 18,796 |

```sh
forge test --match-contract RevocationGasTest -vvvv
```

## Testnet deployment

Set `BASE_SEPOLIA_RPC_URL`, `UNICHAIN_SEPOLIA_RPC_URL`, `LASNA_RPC_URL` and `DEPLOYER_PRIVATE_KEY` in the process environment. Use the same key on all three testnets and fund its address with native gas tokens on Base Sepolia and Unichain Sepolia and lREACT on Lasna. The key owns the Roster and configures the routes on Lasna. The callback proxies and faucet addresses are recorded in the chain config. [Environment variables](config/env.sample) · [Chain config](config/chains.json)

Install Forge, Cast and jq, then run the deployment script from the repo root. It runs on Bash 3.2 and later. Set `REVOKECASCADE_SOLC=.tools/solc-0.8.29` if you used the local compiler override above.

```sh
./tools/bootstrap.sh
# First run only: set aside the committed record of our own testnet run
mv -n deployments/lasna-omni.json deployments/lasna-omni.recorded.json
bash script/deploy-omni.sh
```

The script checks the three chain IDs and the code at each service address. It broadcasts with `forge create` and `cast send` in this order.

1. Deploy the Roster on Base Sepolia to obtain the origin address.
2. Deploy CascadeReactive on Lasna and register both Roster subscriptions with the Omni system contract at `0x8888888888888888888888888888888888888888`. Lasna transactions use a default gas price of 100 gwei. Override it with `LASNA_GAS_PRICE`.
3. Deploy the demo tokens, vault and allowance manager. Each destination takes the callback proxy and the deployed Lasna CascadeReactive address as constructor arguments. Each app receives 100 demo tokens. The manager approves 5 demo tokens per delegate.
4. Set both destination addresses once on Lasna and then on the Roster. The Roster accepts grants after configuration.
5. Call `depositTo(address)` on the Lasna system and the two destination proxies. The script defaults to 0.1 lREACT and 0.01 native currency on each destination. Override the amounts in wei with `REACTIVE_DEPOSIT_WEI`, `VAULT_DEPOSIT_WEI` and `ALLOWANCE_DEPOSIT_WEI`. The script checks all three debts before reporting completion.

Each mined step is recorded in `deployments/lasna-omni.json` with its transaction hash and, for deployments, the contract address. If a command fails after broadcasting, check the deployer's transactions before rerunning. With the same settings the script resumes from the recorded steps. Export the addresses for the reader and demo after deployment.

```sh
export ROSTER_ADDRESS="$(jq -r .addresses.roster deployments/lasna-omni.json)"
export CASCADE_REACTIVE_ADDRESS="$(jq -r .addresses.reactive deployments/lasna-omni.json)"
```

Monitor `debt(address)` at the Omni system and the two proxies. Replenish the affected service with `depositTo(address)` in its chain's native currency. On Lasna, a transfer directly to CascadeReactive increases its own balance. The owner can use its balance to settle outstanding debt with `coverDebt()`. The two destination owners can also use `coverDebt()` if those contracts hold native balances.

```sh
cast send 0x8888888888888888888888888888888888888888 'depositTo(address)' "$CASCADE_REACTIVE_ADDRESS" \
  --rpc-url "$LASNA_RPC_URL" --private-key "$DEPLOYER_PRIVATE_KEY" --legacy --gas-price "${LASNA_GAS_PRICE:-100gwei}" --value 0.1ether
```

If a revocation remains pending after a funding or delivery failure, settle the debt and submit `Roster.revoke(subject, reason)` again to produce a new attempt.

## Demo and latency measurement

The local run is `npm run --silent demo -- --dry-run`. The [demo script](DEMO.md) describes what to show in the submission video.

After deploying and funding the contracts, use a fresh `DEMO_SUBJECT` address and run the following from the repo root. Only the Roster owner signs. Delegate operations are simulated with `eth_call` before and after revocation.

```sh
npm run --silent demo -- --broadcast > demo-result.json
```

The runner records both grant callbacks, submits one Roster revocation, and looks for each destination's `RevocationApplied` event filtered by subject and attempt. It reports the origin and destination transaction hashes, block numbers, Unix-second block timestamps, both origin-to-destination timestamp differences, and the absolute difference between the destination timestamps. Timestamps come from the receipt and event blocks. Independent chain clocks and one-second timestamp resolution affect the differences. The runner fails if both destinations and the two expected reverts cannot be verified.

Set `LASNA_RPC_URL` and `CASCADE_REACTIVE_ADDRESS` to include Lasna telemetry. The runner calls `eth_getLogs` on the deployed CascadeReactive address and matches `RevocationRequested` by subject, attempt and Base Sepolia transaction hash. The `lasna` field contains the request transaction hash, block number and timestamp when observed. It is `null` when telemetry is unavailable. Each destination's `RevocationApplied` receipt confirms execution on that chain.

The deployment addresses, the origin and destination transaction hashes, the Lasna hash and the demo video link for one testnet run are under Testnet run above and in `deployments/`. That run recorded the public testnet deployment, funding, subscription delivery to Lasna, both destination callbacks and block-timestamp timing for one revocation. Latency over repeated runs, proxy gas overhead and billing are not recorded.

## CLI and MCP for agents

Set `ROSTER_ADDRESS`, `BASE_SEPOLIA_RPC_URL` and `UNICHAIN_SEPOLIA_RPC_URL`. The read tools use these three values. After `npm run build`, invoke the CLI from the repository as follows. You can also use `npm link` to put the `revokecascade` command on your PATH.

```sh
npm exec --offline -- revokecascade who "$SUBJECT"
```

The CLI returns JSON with the roster record and per-destination state and reasons. A reported `revocation_pending` can still be exposed. A spent allowance has zero remaining even if the grant once succeeded. On a failed or inconsistent destination read, `unknown` means the exposure could not be verified. The response records the origin and destination block numbers used for its checks. Big integers are JSON strings.

For delivery evidence, provide a starting block on each destination at or before the operation you want to show. The CLI searches through each destination's state snapshot for `GrantApplied` before a Roster revocation or for `RevocationApplied` matching the latest Roster attempt. It reports the associated transaction and block when found. An absent or unavailable event in that range leaves the state report available.

```sh
npm exec --offline -- revokecascade who "$SUBJECT" --from-blocks "$BASE_START_BLOCK" "$UNI_START_BLOCK"
```

Configure your MCP client to run `node /absolute/path/to/RevokeCascade/agent/mcp.ts` over stdio using the same three environment variables. The tools all accept `{ "subject": "0x…" }`.

| Tool | Result |
| --- | --- |
| `grants_of` | Recorded scopes and destination state, including any remaining allowance. |
| `revocations` | Latest Roster attempt and reason with the destination acknowledgments. |
| `exposure` | Known usable permissions, pending changes and scopes with unverified exposure. |

## Limits

- RevokeCascade manages the two integrated apps and the tokens held by the allowance manager. It can revoke a third-party approval only if the approval was made through a manager that owns the tokens. Clearing an EOA-owned token approval requires authorization from that EOA. External DeFi roles, delegations and approvals outside this integration are outside the inspector's coverage.
- Revocation is asynchronous. A delegate may transact before its destination callback lands, and an origin revocation cannot reverse transfers already made. The safety property applies to positive-value operations at each destination after that destination has applied the callback.
- `mirror(subject)` on the deployed CascadeReactive contract on Lasna returns the scope mask and last attempt processed there.
- Each callback requires the configured proxy and the immutable CascadeReactive sender address. The Roster is single-owner, the two routes are fixed, and a revoked address needs replacement by a new delegate address.
- Debt or delivery failure can leave a permission active. The owner can retry with a new Roster attempt after recovery. The reader reports the available destination state and marks unreadable scopes as unknown.
- The deployer, vault and allowance manager use testnet funds and demo tokens. Public network timing is recorded for one run only; proxy gas overhead and billing behavior still require live verification.
