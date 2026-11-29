#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .tmp
export TMPDIR="$PWD/.tmp"

: "${BASE_SEPOLIA_RPC_URL:?Set BASE_SEPOLIA_RPC_URL}"
: "${UNICHAIN_SEPOLIA_RPC_URL:?Set UNICHAIN_SEPOLIA_RPC_URL}"
: "${LASNA_RPC_URL:?Set LASNA_RPC_URL}"
: "${DEPLOYER_PRIVATE_KEY:?Set DEPLOYER_PRIVATE_KEY}"
VAULT_DEPOSIT_WEI=${VAULT_DEPOSIT_WEI:-10000000000000000}
ALLOWANCE_DEPOSIT_WEI=${ALLOWANCE_DEPOSIT_WEI:-10000000000000000}
REACTIVE_DEPOSIT_WEI=${REACTIVE_DEPOSIT_WEI:-100000000000000000}
LASNA_GAS_PRICE=${LASNA_GAS_PRICE:-100gwei}
CONFIG=config/chains.json
MANIFEST=deployments/lasna-omni.json

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

for tool in forge cast jq; do
  command -v "$tool" >/dev/null || fail "$tool is required."
done
for deposit in "$VAULT_DEPOSIT_WEI" "$ALLOWANCE_DEPOSIT_WEI" "$REACTIVE_DEPOSIT_WEI"; do
  [[ $deposit =~ ^[0-9]+$ && ! $deposit =~ ^0+$ ]] || fail "Deposit amounts must be positive integers in wei."
done
[[ $DEPLOYER_PRIVATE_KEY =~ ^0x[[:xdigit:]]{64}$ ]] || fail "Use a 0x-prefixed DEPLOYER_PRIVATE_KEY."

base_id=$(jq -er '.destinations.baseSepolia.chainId' "$CONFIG")
uni_id=$(jq -er '.destinations.unichainSepolia.chainId' "$CONFIG")
lasna_id=$(jq -er '.reactive.chainId' "$CONFIG")
base_proxy=$(jq -er '.destinations.baseSepolia.callbackProxy' "$CONFIG")
uni_proxy=$(jq -er '.destinations.unichainSepolia.callbackProxy' "$CONFIG")
system=$(jq -er '.reactive.systemContract' "$CONFIG")
deployer=$(cast wallet address --private-key "$DEPLOYER_PRIVATE_KEY" 2>/dev/null) || fail "Invalid deployer key."

require_chain() {
  local actual
  actual=$(cast chain-id --rpc-url "$2" 2>/dev/null) || fail "Could not check RPC for chain $1."
  [[ $actual == "$1" ]] || fail "Expected chain $1, got $actual."
}

require_code() {
  local code
  code=$(cast code "$1" --rpc-url "$2" 2>/dev/null) || fail "Could not check code at $1."
  [[ -n $code && $code != 0x ]] || fail "No code at $1."
}

require_chain "$base_id" "$BASE_SEPOLIA_RPC_URL"
require_chain "$uni_id" "$UNICHAIN_SEPOLIA_RPC_URL"
require_chain "$lasna_id" "$LASNA_RPC_URL"
require_code "$base_proxy" "$BASE_SEPOLIA_RPC_URL"
require_code "$uni_proxy" "$UNICHAIN_SEPOLIA_RPC_URL"
require_code "$system" "$LASNA_RPC_URL"

mkdir -p deployments
lock="$TMPDIR/deploy-omni.lock"
mkdir "$lock" 2>/dev/null || fail "Deployment lock exists at $lock."
trap 'rm -f "$lock/manifest.json"; rmdir "$lock"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

plan=$(jq -n \
  --arg deployer "$deployer" --argjson base "$base_id" --argjson uni "$uni_id" --argjson lasna "$lasna_id" \
  --arg baseProxy "$base_proxy" --arg uniProxy "$uni_proxy" --arg system "$system" \
  --arg vaultWei "$VAULT_DEPOSIT_WEI" --arg allowanceWei "$ALLOWANCE_DEPOSIT_WEI" --arg reactiveWei "$REACTIVE_DEPOSIT_WEI" \
  '{deployer: $deployer, chainIds: {baseSepolia: $base, unichainSepolia: $uni, lasna: $lasna},
    providers: {vaultProxy: $baseProxy, allowanceProxy: $uniProxy, system: $system},
    depositWei: {vault: $vaultWei, allowanceManager: $allowanceWei, reactive: $reactiveWei}}')
if [[ -e $MANIFEST ]]; then
  jq -e --argjson plan "$plan" 'del(.addresses, .transactions) == $plan' "$MANIFEST" >/dev/null \
    || fail "$MANIFEST belongs to a different deployment plan."
else
  jq '. + {addresses: {}, transactions: {}}' <<< "$plan" > "$lock/manifest.json"
  mv "$lock/manifest.json" "$MANIFEST"
fi

require_receipt() {
  jq -e '.status | . == "0x1" or . == 1 or . == "1"' >/dev/null <<< "$2" \
    || fail "Transaction failed at $1 ($(jq -r '.transactionHash // "unknown hash"' <<< "$2"))."
}

record_step() {
  local name=$1 hash=$2 address=${3:-}
  jq --arg name "$name" --arg hash "$hash" --arg address "$address" '
    .transactions[$name] = $hash
    | if $address != "" then .addresses[$name] = $address else . end
  ' "$MANIFEST" > "$lock/manifest.json"
  mv "$lock/manifest.json" "$MANIFEST"
  printf '%s %s %s\n' "$name" "$hash" "$address" >&2
}

# The constructor arguments go last because Forge accepts a variadic list.
deploy_contract() {
  local name=$1 rpc=$2 contract=$3 result hash address receipt
  shift 3
  if jq -e --arg name "$name" '.transactions[$name]' "$MANIFEST" >/dev/null; then
    address=$(jq -er --arg name "$name" '.addresses[$name]' "$MANIFEST")
    require_code "$address" "$rpc"
    return
  fi
  set -- "$contract" --broadcast --json --rpc-url "$rpc" --private-key "$DEPLOYER_PRIVATE_KEY" "$@"
  if [[ -n ${REVOKECASCADE_SOLC:-} ]]; then
    set -- --use "$REVOKECASCADE_SOLC" --offline "$@"
  fi
  result=$(forge create "$@" 2>/dev/null) || fail "forge create failed at $name. Check the deployer transactions before retrying."
  hash=$(jq -er '.transactionHash | select(test("^0x[0-9a-fA-F]{64}$"))' <<< "$result") \
    || fail "Missing deployment hash at $name."
  address=$(jq -er '.deployedTo | select(test("^0x[0-9a-fA-F]{40}$"))' <<< "$result") \
    || fail "Missing deployment address at $name ($hash)."
  receipt=$(cast receipt --json --rpc-url "$rpc" "$hash" 2>/dev/null) \
    || fail "Could not read the deployment receipt for $name ($hash)."
  require_receipt "$name" "$receipt"
  record_step "$name" "$hash" "$address"
}

send_tx() {
  local name=$1 rpc=$2 receipt hash
  shift 2
  if jq -e --arg name "$name" '.transactions[$name]' "$MANIFEST" >/dev/null; then
    return
  fi
  receipt=$(cast send --json --rpc-url "$rpc" --private-key "$DEPLOYER_PRIVATE_KEY" "$@" 2>/dev/null) \
    || fail "cast send failed at $name. Check the deployer transactions before retrying."
  require_receipt "$name" "$receipt"
  hash=$(jq -er '.transactionHash | select(test("^0x[0-9a-fA-F]{64}$"))' <<< "$receipt") \
    || fail "Missing transaction hash at $name."
  record_step "$name" "$hash"
}

address_of() {
  jq -er --arg name "$1" '.addresses[$name]' "$MANIFEST"
}

deploy_contract roster "$BASE_SEPOLIA_RPC_URL" src/Roster.sol:Roster
roster=$(address_of roster)

deploy_contract reactive "$LASNA_RPC_URL" src/CascadeReactive.sol:CascadeReactive \
  --legacy --gas-price "$LASNA_GAS_PRICE" --constructor-args "$roster"
reactive=$(address_of reactive)

supply=100000000000000000000
grant_amount=5000000000000000000
deploy_contract baseToken "$BASE_SEPOLIA_RPC_URL" src/DemoAsset.sol:DemoToken --constructor-args "$supply"
deploy_contract uniToken "$UNICHAIN_SEPOLIA_RPC_URL" src/DemoAsset.sol:DemoToken --constructor-args "$supply"
base_token=$(address_of baseToken)
uni_token=$(address_of uniToken)
deploy_contract vault "$BASE_SEPOLIA_RPC_URL" src/RoleVault.sol:RoleVault \
  --constructor-args "$base_proxy" "$reactive" "$base_token"
deploy_contract allowanceManager "$UNICHAIN_SEPOLIA_RPC_URL" src/ManagedAllowance.sol:ManagedAllowance \
  --constructor-args "$uni_proxy" "$reactive" "$uni_token" "$grant_amount"
vault=$(address_of vault)
manager=$(address_of allowanceManager)
send_tx loadVault "$BASE_SEPOLIA_RPC_URL" "$base_token" 'transfer(address,uint256)' "$vault" "$supply"
send_tx loadAllowanceManager "$UNICHAIN_SEPOLIA_RPC_URL" "$uni_token" 'transfer(address,uint256)' "$manager" "$supply"

send_tx configureReactive "$LASNA_RPC_URL" --legacy --gas-price "$LASNA_GAS_PRICE" \
  "$reactive" 'setDestinations(address,address)' "$vault" "$manager"
send_tx configureRoster "$BASE_SEPOLIA_RPC_URL" "$roster" 'setDestinations(address,address)' "$vault" "$manager"

send_tx fundReactive "$LASNA_RPC_URL" --legacy --gas-price "$LASNA_GAS_PRICE" --value "$REACTIVE_DEPOSIT_WEI" \
  "$system" 'depositTo(address)' "$reactive"
send_tx fundVault "$BASE_SEPOLIA_RPC_URL" --value "$VAULT_DEPOSIT_WEI" "$base_proxy" 'depositTo(address)' "$vault"
send_tx fundAllowanceManager "$UNICHAIN_SEPOLIA_RPC_URL" --value "$ALLOWANCE_DEPOSIT_WEI" "$uni_proxy" 'depositTo(address)' "$manager"

for route in reactive vault allowanceManager; do
  case "$route" in
    reactive) provider=$system; rpc=$LASNA_RPC_URL ;;
    vault) provider=$base_proxy; rpc=$BASE_SEPOLIA_RPC_URL ;;
    allowanceManager) provider=$uni_proxy; rpc=$UNICHAIN_SEPOLIA_RPC_URL ;;
  esac
  debt=$(cast call --rpc-url "$rpc" "$provider" 'debt(address)(uint256)' "$(address_of "$route")" 2>/dev/null) \
    || fail "Could not check debt for $route."
  [[ $debt == 0 ]] || fail "$route still owes debt. Top up the provider with depositTo(address)."
done

printf '%s\n' "$MANIFEST"
