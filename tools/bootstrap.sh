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
  solc=.tools/solc-0.8.28
  solc_sha256=9a0fb7e0db2c0641dbae1c5cc645dc686820c83af516226abb1c0a2f76636f25
  if [[ ! -x "$solc" ]]; then
    curl --fail --location --silent --show-error \
      'https://raw.githubusercontent.com/ethereum/solc-bin/gh-pages/linux-amd64/solc-linux-amd64-v0.8.28+commit.7893614a' \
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
if [[ ! -f lib/reactive-lib/src/abstract-base/AbstractReactive.sol ]]; then
  forge install Reactive-Network/reactive-lib@v0.1.1 --no-git
fi
