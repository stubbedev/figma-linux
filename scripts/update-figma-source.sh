#!/usr/bin/env bash
# Pin nix/source.json to the Figma release currently listed in RELEASES.
set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=build.sh
source "$repo_root/build.sh"

readonly FIGMA_PACKAGE_URL_BASE='https://desktop.figma.com/win/build'

# Usage: update_figma_source SOURCE_JSON WORK_DIR
update_figma_source() {
	local source_json=$1 work=$2 latest current
	latest=$(figma_fetch_manifest_version "$FIGMA_RELEASES_URL")
	current=$(jq -er '.version' "$source_json")
	if [[ $latest == "$current" ]]; then
		echo "Figma $current is the latest release"
		return
	fi

	local url="$FIGMA_PACKAGE_URL_BASE/Figma-$latest-full.nupkg"
	local nupkg="$work/Figma-$latest-full.nupkg"
	local electron hash staged
	figma_download_installer "$url" "$nupkg"

	figma_extract_dir="$work/extract"
	extract_figma_nupkg "$nupkg" > /dev/null
	electron=$(figma_electron_version_from_exe "$figma_extract_dir/lib/net45/Figma.exe")
	hash="sha256-$(openssl dgst -sha256 -binary "$nupkg" | base64 -w 0)"

	staged=$(mktemp "$source_json.XXXXXX")
	if ! jq -n --arg version "$latest" --arg url "$url" --arg hash "$hash" --arg electron "$electron" \
		'{version: $version, url: $url, hash: $hash, electron: $electron}' > "$staged"; then
		rm -f -- "$staged"
		return 1
	fi
	mv -- "$staged" "$source_json"
	echo "Updated Figma $current -> $latest (Electron $electron)"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
	scratch=$(mktemp -d)
	trap 'rm -rf -- "$scratch"' EXIT
	update_figma_source "${1:-$repo_root/nix/source.json}" "$scratch"
fi
