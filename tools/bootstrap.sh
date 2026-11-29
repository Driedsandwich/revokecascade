#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .tmp
export TMPDIR="$PWD/.tmp"

if [[ $# -eq 1 && "$1" == --linux-solc ]]; then
  if [[ $(uname -sm) != 'Linux x86_64' ]]; then
    printf '%s\n' '--linux-solc requires Linux amd64.' >&2
    exit 2
  fi
  mkdir -p .tools
  solc=.tools/solc-0.8.29
  solc_sha256=18d418a40dc04d17656b1b5c8a7b35cfbab8942b51f38d005d5b59e8aa6637e0
  if [[ ! -x "$solc" ]]; then
    curl --fail --location --silent --show-error \
      'https://raw.githubusercontent.com/ethereum/solc-bin/gh-pages/linux-amd64/solc-linux-amd64-v0.8.29+commit.ab55807c' \
      --output "$TMPDIR/solc-download"
    printf '%s  %s\n' "$solc_sha256" "$TMPDIR/solc-download" | sha256sum --check
    chmod +x "$TMPDIR/solc-download"
    mv "$TMPDIR/solc-download" "$solc"
  fi
  printf '%s  %s\n' "$solc_sha256" "$solc" | sha256sum --check
elif [[ $# -ne 0 ]]; then
  printf '%s\n' 'Usage: ./tools/bootstrap.sh [--linux-solc]' >&2
  exit 2
fi
if [[ ! -f lib/reactive-lib-omni/src/base/AbstractReactive.sol || ! -f lib/reactive-lib-omni/lib/forge-std/src/Test.sol ]]; then
  forge install Reactive-Network/reactive-lib-omni@v0.1.0 --no-git
fi
