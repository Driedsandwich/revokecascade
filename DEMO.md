# RevokeCascade demo script

Target run time for the submission video is 2 minutes 40 seconds. Use the funded testnet deployment for the recording. The local rehearsal uses `npm run --silent demo -- --dry-run` and requires no keys or RPC.

| Video time | Show | Say |
| --- | --- | --- |
| 0:00–0:25 | The Roster and two destinations in the README diagram. | “I use the same delegate on more than one chain. With RevokeCascade, I can offboard that delegate from one Roster.” |
| 0:25–0:55 | The two grant receipts and their destination confirmations. Show the CLI output and the delegate's successful withdrawal and spend simulations. | “On Base Sepolia it has a vault role. On Unichain Sepolia it can spend a token allowance from my manager.” |
| 0:55–1:20 | One Base Sepolia `Revoked` receipt and, if available, the Lasna ReactVM transaction containing both `Callback` events. Otherwise show both destinations' `RevocationApplied` receipts with the same subject and attempt. | “The Roster emitted one revocation. Both destinations acknowledged that attempt.” |
| 1:20–1:55 | The two destination receipts, their block timestamps and the computed timestamp difference. Show the vault's role removal and the allowance of zero. | “Both destinations recorded the same attempt. These timestamps are from the blocks that included the revocations.” |
| 1:55–2:20 | Both delegate simulations now revert. Run the `exposure` MCP tool for the same wallet and show the current result. | “The delegate can ask the agent what remains. Both managed operations are blocked after delivery.” |
| 2:20–2:40 | Repo URL, deployed addresses, origin and destination hashes, and the ReactVM hash if available. | “This covers permissions registered and issued through these contracts. The two callback deliveries can finish at different times.” |

For the rehearsal, show the Forge output and label its timestamps as model values. A Linux amd64 rehearsal with a read-only home can use the compiler override in the README. For the testnet recording, use the block timestamps and transaction hashes produced during that run. Keep the private key and RPC credentials off screen.
