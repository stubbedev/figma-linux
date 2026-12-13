#!/usr/bin/env bash
# Download the Figma release pinned in nix/source.json and verify its hash.
# Usage: fetch-figma-source.sh DEST_DIR [SOURCE_JSON]; prints the nupkg path.
set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=scripts/figma-version-common.sh
source "$repo_root/scripts/figma-version-common.sh"

dest_dir=${1:?Usage: fetch-figma-source.sh DEST_DIR [SOURCE_JSON]}
source_json=${2:-$repo_root/nix/source.json}

version=$(jq -er '.version' "$source_json")
url=$(jq -er '.url' "$source_json")
expected=$(jq -er '.hash' "$source_json")
nupkg="$dest_dir/Figma-$version-full.nupkg"

figma_download_installer "$url" "$nupkg"
actual=$(figma_sri_hash "$nupkg")
if [[ $actual != "$expected" ]]; then
	rm -f -- "$nupkg"
	echo "Hash mismatch for $url: expected $expected, got $actual" >&2
	exit 1
fi
printf '%s\n' "$nupkg"
