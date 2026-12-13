#!/usr/bin/env bash

#===============================================================================
# Figma Desktop Linux Build Script
# Repackages Figma Desktop (Electron app) for Linux
# Based on claude-desktop-debian architecture
#===============================================================================

# shellcheck source=scripts/figma-version-common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/scripts/figma-version-common.sh"
# shellcheck source=scripts/launcher-common.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/scripts/launcher-common.sh"

# Global variables (set by functions, used throughout)
architecture=''
distro_family=''  # debian, rpm, or unknown
figma_download_url=''
figma_exe_filename='FigmaSetup.exe'
version=''
build_format=''  # Will be set based on distro if not specified
cleanup_action='yes'
perform_cleanup=false
local_exe_path=''
local_nupkg_path=''
original_user=''
original_home=''
project_root=''
work_dir=''
app_staging_dir=''
chosen_electron_module_path=''
asar_exec=''
figma_extract_dir=''
electron_resources_dest=''
final_output_path=''
electron_version=''
manifest_version=''
installer_version=''

# Package metadata (constants)
readonly PACKAGE_NAME='figma-desktop'
readonly MAINTAINER='Figma Desktop Linux Maintainers'
readonly DESCRIPTION='Figma Desktop for Linux'

# Electron version must match the one Figma's Windows build uses, otherwise
# the bundled app.asar (preload scripts, native bindings) becomes incompatible
# and auth flows fail with errors like "Unable to load preload script". Detect
# the version embedded in Figma.exe at build time; this constant is only the
# fallback when detection fails.
readonly FALLBACK_ELECTRON_VERSION='45.7.0'

# Figma download URLs
readonly FIGMA_RELEASES_URL='https://desktop.figma.com/win/RELEASES'
readonly FIGMA_EXE_URL='https://desktop.figma.com/win/FigmaSetup.exe'

#===============================================================================
# Utility Functions
#===============================================================================

check_command() {
	if ! command -v "$1" &> /dev/null; then
		echo "$1 not found"
		return 1
	else
		echo "$1 found"
		return 0
	fi
}

# Succeeds when any argument names an existing path; pass an unquoted glob.
any_file_exists() {
	local path
	for path in "$@"; do
		[[ -e $path ]] && return 0
	done
	return 1
}

patch_results=()

# Record whether a patch applied. A missing required patch fails the build in
# report_patches; a missing optional one is reported and the build goes on.
# Usage: record_patch NAME required|optional applied|missing
record_patch() {
	patch_results+=("$1 $2 $3")
	if [[ $3 == applied ]]; then
		echo "Patch $1: applied"
	else
		echo "Warning: patch $1 ($2) did not apply - Figma may have changed" >&2
	fi
}

# Print every recorded patch, list missing ones in $PATCH_REPORT when set, and
# fail when a required patch is missing.
report_patches() {
	local entry name level outcome missing_required=0
	echo 'Patch summary:'
	for entry in "${patch_results[@]}"; do
		read -r name level outcome <<< "$entry"
		printf '  %-34s %-9s %s\n' "$name" "$level" "$outcome"
		[[ $outcome == applied ]] && continue
		if [[ -n ${PATCH_REPORT:-} ]]; then
			printf '%s %s\n' "$name" "$level" >> "$PATCH_REPORT" || exit 1
		fi
		[[ $level == required ]] && missing_required=1
	done
	if (( missing_required )); then
		echo 'Required patches did not apply; this Figma release needs the patches updated.' >&2
		exit 1
	fi
}

section_header() {
	echo -e "\033[1;36m--- $1 ---\033[0m"
}

section_footer() {
	echo -e "\033[1;36m--- End $1 ---\033[0m"
}

#===============================================================================
# Setup Functions
#===============================================================================

detect_architecture() {
	section_header 'Architecture Detection'
	echo 'Detecting system architecture...'

	local raw_arch
	raw_arch=$(uname -m) || {
		echo 'Failed to detect architecture' >&2
		exit 1
	}
	echo "Detected machine architecture: $raw_arch"

	case "$raw_arch" in
		x86_64)
			architecture='amd64'
			echo 'Configured for amd64 (x86_64) build.'
			;;
		*)
			echo "Unsupported architecture: $raw_arch. Figma Desktop Windows installer is only available for x86_64." >&2
			exit 1
			;;
	esac

	echo "Target Architecture: $architecture"
	section_footer 'Architecture Detection'
}

detect_distro() {
	section_header 'Distribution Detection'
	echo 'Detecting Linux distribution family...'

	if [[ -f /etc/debian_version ]]; then
		distro_family='debian'
		echo "Detected Debian-based distribution"
	elif [[ -f /etc/fedora-release ]]; then
		distro_family='rpm'
		echo "Detected Fedora"
	elif [[ -f /etc/redhat-release ]]; then
		distro_family='rpm'
		echo "Detected Red Hat-based distribution"
	else
		distro_family='unknown'
		echo "Warning: Could not detect distribution family"
		echo "  AppImage build will still work, but native packages (deb/rpm) may not"
	fi

	echo "Distribution: $(grep 'PRETTY_NAME' /etc/os-release 2>/dev/null | cut -d'"' -f2 || echo 'Unknown')"
	echo "Distribution family: $distro_family"
	section_footer 'Distribution Detection'
}

check_system_requirements() {
	# Allow running as root in CI/container environments
	if (( EUID == 0 )); then
		if [[ -n ${CI:-} || -n ${GITHUB_ACTIONS:-} || -f /.dockerenv ]]; then
			echo 'Running as root in CI/container environment (allowed)'
		else
			echo 'This script should not be run using sudo or as the root user.' >&2
			echo 'It will prompt for sudo password when needed for specific actions.' >&2
			echo 'Please run as a normal user.' >&2
			exit 1
		fi
	fi

	original_user=$(whoami)
	original_home=$(getent passwd "$original_user" | cut -d: -f6)
	if [[ -z $original_home ]]; then
		echo "Could not determine home directory for user $original_user." >&2
		exit 1
	fi
	echo "Running as user: $original_user (Home: $original_home)"

	# Check for NVM and source it if found
	if [[ -d $original_home/.nvm ]]; then
		echo "Found NVM installation for user $original_user, checking for Node.js 22.12+..."
		export NVM_DIR="$original_home/.nvm"
		if [[ -s $NVM_DIR/nvm.sh ]]; then
			# shellcheck disable=SC1091
			\. "$NVM_DIR/nvm.sh"
			local node_bin_path=''
			node_bin_path=$(nvm which current | xargs dirname 2>/dev/null || \
				find "$NVM_DIR/versions/node" -maxdepth 2 -type d -name 'bin' | sort -V | tail -n 1)

			if [[ -n $node_bin_path && -d $node_bin_path ]]; then
				echo "Adding NVM Node bin path to PATH: $node_bin_path"
				export PATH="$node_bin_path:$PATH"
			else
				echo 'Warning: Could not determine NVM Node bin path.'
			fi
		else
			echo 'Warning: nvm.sh script not found or not sourceable.'
		fi
	fi

	echo 'System Information:'
	echo "Distribution: $(grep 'PRETTY_NAME' /etc/os-release 2>/dev/null | cut -d'"' -f2 || echo 'Unknown')"
	echo "Distribution family: $distro_family"
	echo "Target Architecture: $architecture"
}

parse_arguments() {
	section_header 'Argument Parsing'

	project_root="$(pwd)"
	work_dir="$project_root/build"
	app_staging_dir="$work_dir/electron-app"

	# Set default build format based on detected distro
	case "$distro_family" in
		debian) build_format='deb' ;;
		rpm) build_format='rpm' ;;
		*) build_format='appimage' ;;
	esac

	while (( $# > 0 )); do
		case "$1" in
			-b|--build|-c|--clean|-e|--exe|-n|--nupkg)
				if [[ -z ${2:-} || $2 == -* ]]; then
					echo "Error: Argument for $1 is missing" >&2
					exit 1
				fi
				case "$1" in
					-b|--build) build_format="$2" ;;
					-c|--clean) cleanup_action="$2" ;;
					-e|--exe) local_exe_path="$2" ;;
					-n|--nupkg) local_nupkg_path="$2" ;;
				esac
				shift 2
				;;
			-h|--help)
				echo "Usage: $0 [--build deb|rpm|appimage] [--clean yes|no] [--exe /path/to/FigmaSetup.exe | --nupkg /path/to/Figma-VERSION-full.nupkg]"
				echo '  --build: Specify the build format (deb, rpm, or appimage).'
				echo "           Default: auto-detected based on distro (current: $build_format)"
				echo '  --clean: Specify whether to clean intermediate build files (yes or no). Default: yes'
				echo '  --exe:   Use a local Figma installer exe instead of downloading'
				echo '  --nupkg: Use a local Figma-VERSION-full.nupkg instead of downloading'
				exit 0
				;;
			*)
				echo "Unknown option: $1" >&2
				echo 'Use -h or --help for usage information.' >&2
				exit 1
				;;
		esac
	done

	# Validate arguments
	build_format="${build_format,,}"
	cleanup_action="${cleanup_action,,}"

	if [[ $build_format != 'deb' && $build_format != 'rpm' && $build_format != 'appimage' ]]; then
		echo "Invalid build format specified: '$build_format'. Must be 'deb', 'rpm', or 'appimage'." >&2
		exit 1
	fi

	# Warn if building native package for wrong distro
	if [[ $build_format == 'deb' && $distro_family != 'debian' ]]; then
		echo "Warning: Building .deb package on non-Debian system ($distro_family). This may fail." >&2
	elif [[ $build_format == 'rpm' && $distro_family != 'rpm' ]]; then
		echo "Warning: Building .rpm package on non-RPM system ($distro_family). This may fail." >&2
	fi
	if [[ -n $local_exe_path && -n $local_nupkg_path ]]; then
		echo 'Use either --exe or --nupkg, not both.' >&2
		exit 1
	fi
	if [[ $cleanup_action != 'yes' && $cleanup_action != 'no' ]]; then
		echo "Invalid cleanup option specified: '$cleanup_action'. Must be 'yes' or 'no'." >&2
		exit 1
	fi

	echo "Selected build format: $build_format"
	echo "Cleanup intermediate files: $cleanup_action"

	[[ $cleanup_action == 'yes' ]] && perform_cleanup=true

	section_footer 'Argument Parsing'
}

check_dependencies() {
	echo 'Checking dependencies...'
	local deps_to_install=''
	local common_deps='7z wget curl convert wrestool'
	local all_deps="$common_deps"

	# Add format-specific dependencies
	case "$build_format" in
		deb) all_deps="$all_deps dpkg-deb" ;;
		rpm) all_deps="$all_deps rpmbuild" ;;
	esac

	# Command-to-package mappings per distro family
	declare -A debian_pkgs=(
		[7z]='p7zip-full' [wget]='wget' [curl]='curl'
		[convert]='imagemagick' [wrestool]='icoutils'
		[dpkg-deb]='dpkg-dev' [rpmbuild]='rpm'
	)
	declare -A rpm_pkgs=(
		[7z]='7zip' [wget]='wget' [curl]='curl'
		[convert]='ImageMagick' [wrestool]='icoutils'
		[dpkg-deb]='dpkg' [rpmbuild]='rpm-build'
	)

	local cmd
	for cmd in $all_deps; do
		if ! check_command "$cmd"; then
			case "$distro_family" in
				debian)
					deps_to_install="$deps_to_install ${debian_pkgs[$cmd]}"
					;;
				rpm)
					deps_to_install="$deps_to_install ${rpm_pkgs[$cmd]}"
					;;
				*)
					echo "Warning: Cannot auto-install '$cmd' on unknown distro. Please install manually." >&2
					;;
			esac
		fi
	done

	if [[ -n $deps_to_install ]]; then
		echo "System dependencies needed:$deps_to_install"

		# Determine if we need sudo (skip if already root)
		local sudo_cmd='sudo'
		if (( EUID == 0 )); then
			sudo_cmd=''
			echo 'Installing as root (no sudo needed)...'
		else
			echo 'Attempting to install using sudo...'
			if ! sudo -v; then
				echo 'Failed to validate sudo credentials. Please ensure you can run sudo.' >&2
				exit 1
			fi
		fi

		case "$distro_family" in
			debian)
				if ! $sudo_cmd apt update; then
					echo "Failed to run 'apt update'." >&2
					exit 1
				fi
				# shellcheck disable=SC2086
				if ! $sudo_cmd apt install -y $deps_to_install; then
					echo "Failed to install dependencies using 'apt install'." >&2
					exit 1
				fi
				;;
			rpm)
				# shellcheck disable=SC2086
				if ! $sudo_cmd dnf install -y $deps_to_install; then
					echo "Failed to install dependencies using 'dnf install'." >&2
					exit 1
				fi
				;;
			*)
				echo "Cannot auto-install dependencies on unknown distro." >&2
				echo "Please install these packages manually: $deps_to_install" >&2
				exit 1
				;;
		esac
		echo 'System dependencies installed successfully.'
	fi
}

setup_work_directory() {
	# Preserve --exe/--nupkg before clearing build/, including relative paths and symlinks.
	local local_input=${local_exe_path:-$local_nupkg_path} saved_input='' input_name=''
	if [[ -n $local_input ]]; then
		if [[ ! -f $local_input ]]; then
			echo "Local Figma package not found: $local_input" >&2
			exit 1
		fi
		saved_input=$(mktemp "$project_root/.figma-input.XXXXXX") || exit 1
		if ! cp -- "$local_input" "$saved_input"; then
			rm -f -- "$saved_input"
			exit 1
		fi
	fi
	if ! rm -rf -- "$work_dir" || ! mkdir -p "$app_staging_dir"; then
		[[ -z $saved_input ]] || rm -f -- "$saved_input"
		exit 1
	fi
	[[ -n $saved_input ]] || return 0
	if [[ -n $local_exe_path ]]; then
		input_name=$figma_exe_filename
	else
		input_name=$(basename -- "$local_nupkg_path")
	fi
	if ! mv -- "$saved_input" "$work_dir/$input_name"; then
		rm -f -- "$saved_input"
		exit 1
	fi
	if [[ -n $local_exe_path ]]; then
		local_exe_path="$work_dir/$input_name"
	else
		local_nupkg_path="$work_dir/$input_name"
	fi
}

setup_nodejs() {
	section_header 'Node.js Setup'
	echo 'Checking Node.js version...'

	local node_version_ok=false
	if command -v node &> /dev/null; then
		local node_version node_major node_minor
		node_version=$(node --version | cut -d'v' -f2)
		node_major="${node_version%%.*}"
		node_minor="${node_version#*.}"
		node_minor="${node_minor%%.*}"
		echo "System Node.js version: v$node_version"

		if (( node_major > 22 || (node_major == 22 && node_minor >= 12) )); then
			echo "System Node.js version is adequate (v$node_version)"
			node_version_ok=true
		else
			echo "System Node.js version is too old (v$node_version). Need v22.12+"
		fi
	else
		echo 'Node.js not found in system'
	fi

	if [[ $node_version_ok == true ]]; then
		section_footer 'Node.js Setup'
		return 0
	fi

	# Node.js version inadequate - install locally
	echo 'Installing Node.js v22 locally in build directory...'

	local node_arch='x64'
	local node_version_to_install='22.23.1'
	local node_tarball="node-v${node_version_to_install}-linux-${node_arch}.tar.xz"
	local node_url="https://nodejs.org/dist/v${node_version_to_install}/${node_tarball}"
	local node_install_dir="$work_dir/node"

	echo "Downloading Node.js v${node_version_to_install} for ${node_arch}..."
	cd "$work_dir" || exit 1
	if ! wget -O "$node_tarball" "$node_url"; then
		echo "Failed to download Node.js from $node_url" >&2
		cd "$project_root" || exit 1
		exit 1
	fi

	echo 'Extracting Node.js...'
	if ! tar -xf "$node_tarball"; then
		echo 'Failed to extract Node.js tarball' >&2
		cd "$project_root" || exit 1
		exit 1
	fi

	mv "node-v${node_version_to_install}-linux-${node_arch}" "$node_install_dir" || exit 1
	export PATH="$node_install_dir/bin:$PATH"

	if command -v node &> /dev/null; then
		echo "Local Node.js installed successfully: $(node --version)"
	else
		echo 'Failed to install local Node.js' >&2
		cd "$project_root" || exit 1
		exit 1
	fi

	rm -f "$node_tarball"
	cd "$project_root" || exit 1
	section_footer 'Node.js Setup'
}

setup_electron_asar() {
	section_header 'Electron & Asar Setup'

	echo "Ensuring local Electron and Asar installation in $work_dir..."
	cd "$work_dir" || exit 1

	if [[ ! -f package.json ]]; then
		echo "Creating temporary package.json in $work_dir for local install..."
		echo '{"name":"figma-desktop-build","version":"0.0.1","private":true}' > package.json
	fi

	local electron_dist_path="$work_dir/node_modules/electron/dist"
	local asar_bin_path="$work_dir/node_modules/.bin/asar"
	local install_needed=false

	[[ ! -d $electron_dist_path ]] && echo 'Electron distribution not found.' && install_needed=true
	[[ ! -f $asar_bin_path ]] && echo 'Asar binary not found.' && install_needed=true

	if [[ $install_needed == true ]]; then
		echo "Installing Electron $electron_version and Asar locally into $work_dir..."
		# asar 4.2.1+ rejects Figma's app.asar header (/.codesign has size -1000).
		if ! npm install --no-save "electron@$electron_version" "@electron/asar@${FIGMA_ASAR_VERSION:-4.2.0}"; then
			echo 'Failed to install Electron and/or Asar locally.' >&2
			cd "$project_root" || exit 1
			exit 1
		fi
		echo 'Electron and Asar installation command finished.'

		# Electron 37+ removed the postinstall hook that downloads the platform
		# binary, so npm install only fetches the npm package. Run install.js
		# explicitly to download and extract the actual Electron runtime.
		local electron_install_script="$work_dir/node_modules/electron/install.js"
		if [[ ! -d $electron_dist_path && -f $electron_install_script ]]; then
			echo 'Downloading Electron platform binary (install.js)...'
			if ! node "$electron_install_script"; then
				echo 'Failed to download Electron platform binary.' >&2
				cd "$project_root" || exit 1
				exit 1
			fi
		fi
	else
		echo 'Local Electron distribution and Asar binary already present.'
	fi

	if [[ -d $electron_dist_path ]]; then
		echo "Found Electron distribution directory at $electron_dist_path."
		chosen_electron_module_path="$(realpath "$work_dir/node_modules/electron")"
		echo "Setting Electron module path for copying to $chosen_electron_module_path."
	else
		echo "Failed to find Electron distribution directory at '$electron_dist_path' after installation attempt." >&2
		cd "$project_root" || exit 1
		exit 1
	fi

	if [[ -f $asar_bin_path ]]; then
		asar_exec="$(realpath "$asar_bin_path")"
		echo "Found local Asar binary at $asar_exec."
	else
		echo "Failed to find Asar binary at '$asar_bin_path' after installation attempt." >&2
		cd "$project_root" || exit 1
		exit 1
	fi

	cd "$project_root" || exit 1

	if [[ -z $chosen_electron_module_path || ! -d $chosen_electron_module_path ]]; then
		echo 'Critical error: Could not resolve a valid Electron module path to copy.' >&2
		exit 1
	fi

	echo "Using Electron module path: $chosen_electron_module_path"
	echo "Using asar executable: $asar_exec"
	section_footer 'Electron & Asar Setup'
}

#===============================================================================
# Download and Extract Functions
#===============================================================================

resolve_figma_version() {
	section_header 'Resolving Figma Version'

	figma_download_url="$FIGMA_EXE_URL"
	if [[ -n $local_exe_path || -n $local_nupkg_path ]]; then
		echo 'Using local Figma package; skipping online RELEASES lookup.'
	elif manifest_version=$(figma_fetch_manifest_version "$FIGMA_RELEASES_URL"); then
		echo "manifest_version: $manifest_version"
	else
		echo 'Warning: RELEASES unavailable or invalid; using the downloaded installer as source of truth.' >&2
	fi
	echo "Download URL: $figma_download_url"

	section_footer 'Resolving Figma Version'
}

# Extract a Figma-VERSION-full.nupkg into figma_extract_dir and set version.
extract_figma_nupkg() {
	local nupkg_path=$1
	installer_version=$(figma_version_from_nupkg "$(basename -- "$nupkg_path")") || exit 1
	version=$installer_version
	echo "Extracting $nupkg_path into $figma_extract_dir..."
	mkdir -p "$figma_extract_dir" || exit 1
	if ! 7z x -y "$nupkg_path" -o"$figma_extract_dir"; then
		echo "Failed to extract $nupkg_path" >&2
		exit 1
	fi
	echo 'Resources extracted from nupkg'
}

download_figma_installer() {
	section_header 'Download Figma Installer'

	figma_extract_dir="$work_dir/figma-extract"
	if [[ -n $local_nupkg_path ]]; then
		echo "Using local Figma package: $local_nupkg_path"
		echo "Package SHA-256: $(sha256sum "$local_nupkg_path" | cut -d' ' -f1)"
		extract_figma_nupkg "$local_nupkg_path"
		echo "selected_version: $version"
		section_footer 'Download Figma Installer'
		return
	fi

	local figma_exe_path="$work_dir/$figma_exe_filename"

	if [[ -n $local_exe_path ]]; then
		echo "Using local Figma installer: $local_exe_path"
		# setup_work_directory has already preserved this installer in build/.
		if [[ $local_exe_path != "$figma_exe_path" ]]; then
			cp -- "$local_exe_path" "$figma_exe_path" || exit 1
		fi
		echo 'Local installer ready in build directory'
	else
		echo "Downloading Figma Desktop installer..."
		if ! figma_download_installer "$figma_download_url" "$figma_exe_path"; then
			echo "Failed to download Figma Desktop installer from $figma_download_url" >&2
			exit 1
		fi
		echo "Download complete: $figma_exe_filename"
	fi

	local nupkg_name
	nupkg_name=$(figma_installer_nupkg "$figma_exe_path") || exit 1
	echo "manifest_version: ${manifest_version:-unavailable (or local installer)}"
	echo "Installer SHA-256: $(sha256sum "$figma_exe_path" | cut -d' ' -f1)"

	echo "Extracting resources from $figma_exe_filename..."
	mkdir -p "$figma_extract_dir" || exit 1
	if ! 7z x -y "$figma_exe_path" -o"$figma_extract_dir"; then
		echo 'Failed to extract installer' >&2
		exit 1
	fi
	extract_figma_nupkg "$figma_extract_dir/$nupkg_name"
	echo "installer_version: $installer_version"
	echo "selected_version: $version"
	if [[ -n $manifest_version && $manifest_version != "$installer_version" ]]; then
		echo "Warning: RELEASES ($manifest_version) and installer ($installer_version) differ; using installer version." >&2
	fi

	section_footer 'Download Figma Installer'
}

#===============================================================================
# Patching Functions
#===============================================================================

detect_electron_version() {
	section_header 'Detecting Electron Version'

	# Figma's Windows binary embeds its Electron version in the user-agent
	# string, e.g. "Electron/39.8.6". The bundled app.asar (preload scripts,
	# native bindings) only works on a matching Electron major.
	local detected=''
	detected=$(figma_electron_version_from_exe "$figma_extract_dir/lib/net45/Figma.exe") || detected=''

	if [[ -n ${FIGMA_ELECTRON_VERSION:-} ]]; then
		electron_version="$FIGMA_ELECTRON_VERSION"
		echo "Using Electron version override: $electron_version (detected: ${detected:-none})"
	elif [[ -n $detected ]]; then
		electron_version="$detected"
		echo "Detected Electron version from Figma.exe: $electron_version"
	else
		electron_version="$FALLBACK_ELECTRON_VERSION"
		echo "Could not detect Electron version, using fallback: $electron_version" >&2
	fi

	section_footer 'Detecting Electron Version'
}

extract_app_asar() {
	section_header 'Extracting app.asar'

	echo 'Processing app.asar...'
	local asar_source="$figma_extract_dir/lib/net45/resources/app.asar"
	local unpacked_source="$figma_extract_dir/lib/net45/resources/app.asar.unpacked"

	if [[ ! -f $asar_source ]]; then
		echo "app.asar not found at $asar_source" >&2
		exit 1
	fi

	cp "$asar_source" "$app_staging_dir/" || exit 1
	if [[ -d $unpacked_source ]]; then
		cp -a "$unpacked_source" "$app_staging_dir/" || exit 1
	fi

	cd "$app_staging_dir" || exit 1

	# Extract app.asar - use Node.js script to handle Figma's special asar format
	# (Figma's asar has entries with size=-1000 that crash standard extraction)
	echo 'Extracting app.asar contents (handling Figma-specific format)...'
	node -e "
const asar = require('@electron/asar');
const fs = require('fs');
const path = require('path');
const asarPath = 'app.asar';
const outDir = 'app.asar.contents';
const header = JSON.parse(asar.getRawHeader(asarPath).headerString);

function walk(obj, prefix) {
  const results = [];
  if (obj.files) {
    for (const [name, data] of Object.entries(obj.files)) {
      const fullPath = prefix + '/' + name;
      if (data.files) {
        results.push(...walk(data, fullPath));
      } else {
        results.push({ path: fullPath, size: data.size, offset: data.offset, unpacked: !!data.unpacked });
      }
    }
  }
  return results;
}

const files = walk(header, '');
fs.mkdirSync(outDir, { recursive: true });

const asarBuf = fs.readFileSync(asarPath);
const headerBufSize = asarBuf.readUInt32LE(4);
const dataStart = 8 + headerBufSize;

let extracted = 0, skipped = 0;
for (const f of files) {
  const outPath = path.join(outDir, f.path);
  fs.mkdirSync(path.dirname(outPath), { recursive: true });

  if (f.unpacked || f.size < 0 || f.offset === undefined) {
    skipped++;
    continue;
  }

  try {
    const buf = Buffer.alloc(f.size);
    const fileOffset = parseInt(f.offset);
    asarBuf.copy(buf, 0, dataStart + fileOffset, dataStart + fileOffset + f.size);
    fs.writeFileSync(outPath, buf);
    extracted++;
  } catch(e) {
    console.error('Failed to extract:', f.path, e.message);
  }
}
console.log('Extracted: ' + extracted + ' files, Skipped: ' + skipped + ' (unpacked/special)');
" || exit 1

	echo 'app.asar extraction complete'
	cd "$project_root" || exit 1
	section_footer 'Extracting app.asar'
}

patch_app_asar() {
	section_header 'Patching app.asar'

	cd "$app_staging_dir" || exit 1

	# ---- Frame fix wrapper ----
	echo 'Creating BrowserWindow frame fix wrapper...'
	local original_main
	original_main=$(node -e "const pkg = require('./app.asar.contents/package.json'); console.log(pkg.main);")
	echo "Original main entry: $original_main"

	cp "$project_root/scripts/frame-fix-wrapper.js" app.asar.contents/frame-fix-wrapper.js || exit 1

	cat > app.asar.contents/frame-fix-entry.js << EOFENTRY
// Load frame fix first
require('./frame-fix-wrapper.js');
// Then load original main
require('./${original_main}');
EOFENTRY

	# ---- Patch BrowserWindow creation in main.js ----
	echo 'Patching BrowserWindow creation for native frames...'
	local main_js='app.asar.contents/main.js'
	if [[ -f $main_js ]]; then
		# frame:!1 -> frame:true (minified false)
		sed -i 's/frame:!1/frame:true/g' "$main_js"
		# frame:!0 -> frame:true (minified true with NOT, i.e. false)
		sed -i 's/frame:!0/frame:true/g' "$main_js"
		# frame:false -> frame:true
		sed -i 's/frame[[:space:]]*:[[:space:]]*false/frame:true/g' "$main_js"
		# Remove titleBarStyle:"hidden"
		sed -i 's/titleBarStyle:"hidden"/titleBarStyle:"default"/g' "$main_js"
		echo "Patched $main_js for native frames"

		# ---- Patch openFile to allow duplicate tabs (with tray toggle + persistent state) ----
		# Adds a toggle to tray menu that persists across restarts using Figma's
		# built-in settings system (H() to read, Me() to write).
		echo 'Patching openFile IPC for duplicate tabs with persistent tray toggle...'
		if node -e "
const fs = require('fs');
let code = fs.readFileSync('$main_js', 'utf8');
let patched = 0;

// 1) Add allowDuplicateTabs:!1 to the default state object (next to showFigmaInMenuBar:!0)
// Pattern is stable — 'showFigmaInMenuBar:!0' is a property name, not a variable
if (code.includes('showFigmaInMenuBar:!0,allowDuplicateTabs:!1')) {
  console.log('1/5: allowDuplicateTabs already in default state');
  patched++;
} else if (code.includes('showFigmaInMenuBar:!0')) {
  code = code.replace('showFigmaInMenuBar:!0', 'showFigmaInMenuBar:!0,allowDuplicateTabs:!1');
  patched++;
} else {
  console.error('Warning: default state pattern not found');
}

// 2) Add state restore validation (next to showFigmaInMenuBar restore)
// Regex: \"showFigmaInMenuBar\"in VAR&&typeof VAR.showFigmaInMenuBar==\"boolean\"&&(STATE.showFigmaInMenuBar=VAR.showFigmaInMenuBar)
const restorePattern = /\"showFigmaInMenuBar\"in (\w+)&&typeof \1\.showFigmaInMenuBar==\"boolean\"&&\((\w+)\.showFigmaInMenuBar=\1\.showFigmaInMenuBar\)/;
const restoreMatch = code.match(restorePattern);
if (restoreMatch) {
  const [fullMatch, inputVar, stateVar] = restoreMatch;
  if (code.includes(stateVar + '.allowDuplicateTabs=' + inputVar + '.allowDuplicateTabs')) {
    console.log('2/5: allowDuplicateTabs restore already present');
    patched++;
  } else {
    const restoreAdd = ',\"allowDuplicateTabs\"in ' + inputVar + '&&typeof ' + inputVar + '.allowDuplicateTabs==\"boolean\"&&(' + stateVar + '.allowDuplicateTabs=' + inputVar + '.allowDuplicateTabs)';
    code = code.replace(fullMatch, fullMatch + restoreAdd);
    patched++;
  }
} else {
  console.error('Warning: state restore pattern not found');
}

// 3) Patch openFileTab default parameter to read from persistent state
// Regex: allowDuplicateTab:VAR=!1  (VAR is any minified name)
// Also find the settings getter function: look for se().showFigmaInMenuBar pattern
const getterMatch = code.match(/(\w+)\(\)\.showFigmaInMenuBar/);
const getterFn = getterMatch ? getterMatch[1] : null;
const defaultPattern = /allowDuplicateTab:(\w+)=!1/;
const defaultMatch = code.match(defaultPattern);
if (defaultMatch && getterFn) {
  const [fullMatch, varName] = defaultMatch;
  const newDefault = 'allowDuplicateTab:' + varName + '=(typeof ' + getterFn + '===\"function\"?' + getterFn + '().allowDuplicateTabs:!1)';
  code = code.replace(fullMatch, newDefault);
  patched++;
} else {
  console.error('Warning: openFileTab default parameter pattern not found (defaultMatch:', !!defaultMatch, 'getterFn:', getterFn, ')');
}

// Find the settings setter function: look for pt({showFigmaInMenuBar:...}) pattern
const setterMatch = code.match(/(\w+)\(\{showFigmaInMenuBar:\w+\.checked\}\)/);
const setterFn = setterMatch ? setterMatch[1] : null;

// 4) Add toggle checkbox to tray context menu using persistent state
// Regex: FN1(),FN2(),FN3(),FN4({inTrayContextMenu:!0})
const trayPattern = /(\w+\(\),\w+\(\),\w+\(\)),(\w+)\(\{inTrayContextMenu:!0\}\)/;
const trayMatch = code.match(trayPattern);
if (trayMatch && getterFn && setterFn) {
  const [fullMatch, prefix, lastFn] = trayMatch;
  if (fullMatch.includes('Allow Duplicate Tabs')) {
    console.log('4/5: tray menu toggle already present');
    patched++;
  } else {
    const toggle = ',{label:\"Allow Duplicate Tabs\",type:\"checkbox\",checked:' + getterFn + '().allowDuplicateTabs,click(n){' + setterFn + '({allowDuplicateTabs:n.checked})}}';
    code = code.replace(fullMatch, prefix + toggle + ',' + lastFn + '({inTrayContextMenu:!0})');
    patched++;
  }
} else {
  console.error('Warning: tray menu pattern not found (trayMatch:', !!trayMatch, 'getterFn:', getterFn, 'setterFn:', setterFn, ')');
}

// 5) Add 'Show App' button to tray context menu (after Allow Duplicate Tabs)
// Find the anchor: end of Allow Duplicate Tabs entry followed by the settings/quit function
// Pattern: }},FNLAST({inTrayContextMenu:!0}) — we insert Show App between them
const wmMatch = code.match(/(\w+)\.lastFocusedWindow\(\)/);
const wmVar = wmMatch ? wmMatch[1] : null;
const showAppAnchor = /\}\},(\w+)\(\{inTrayContextMenu:!0\}\)/;
const showAppMatch = code.match(showAppAnchor);
if (wmVar && showAppMatch && !code.includes('Show App')) {
  const [anchorStr, lastFn] = showAppMatch;
  const showApp = '}},{label:\"Show App\",click(){let w=' + wmVar + '.lastFocusedWindow();w?w.makeVisible():' + wmVar + '.createOrRestoreNewWindow()}},' + lastFn + '({inTrayContextMenu:!0})';
  code = code.replace(anchorStr, showApp);
  console.log('Show App button added to tray menu');
} else if (code.includes('Show App')) {
  console.log('Show App already present');
} else {
  console.error('Warning: Could not add Show App to tray menu');
}

// 6) Add toggle to Preferences menu
// Regex: function PREFSFN(){let VAR=[SETTINGSFN()]
const prefsPattern = /function (\w+)\(\)\{let (\w+)=\[(\w+)\(\)\]/;
const prefsMatch = code.match(prefsPattern);
if (prefsMatch && getterFn && setterFn) {
  const [fullMatch, prefsFn, arrVar, settingsFn] = prefsMatch;
  // Verify this is the right function by checking settingsFn matches the one used in tray
  if (fullMatch.includes('Allow Duplicate Tabs')) {
    console.log('5/5: Preferences menu toggle already present');
    patched++;
  } else {
    const toggle = ',{label:\"Allow Duplicate Tabs\",type:\"checkbox\",checked:' + getterFn + '().allowDuplicateTabs,click(' + arrVar + '){' + setterFn + '({allowDuplicateTabs:' + arrVar + '.checked})}}';
    code = code.replace(fullMatch, 'function ' + prefsFn + '(){let ' + arrVar + '=[' + settingsFn + '()' + toggle + ']');
    patched++;
  }
} else {
  console.error('Warning: Preferences menu pattern not found');
}

fs.writeFileSync('$main_js', code);
console.log('Duplicate tabs patch applied (' + patched + '/5 patches)');
process.exit(patched === 5 ? 0 : 3);
"; then
			record_patch duplicate-tabs optional applied
		else
			record_patch duplicate-tabs optional missing
		fi

		# ---- Enable Windows-style app menu popup on Linux ----
		# The dropdown menu button in the tab bar calls getWindowsAppMenu().popup(),
		# but windowsAppMenu is only built when process.platform==="win32".
		# Remove the platform gate so the menu is also built on Linux.
		sed -i 's|process.platform==="win32"&&(this.windowsAppMenu=|process.platform!=="darwin"\&\&(this.windowsAppMenu=|' "$main_js"
		if grep -q 'process.platform!=="darwin"&&(this.windowsAppMenu=' "$main_js"; then
			record_patch app-menu-popup optional applied
		else
			record_patch app-menu-popup optional missing
		fi
	fi

	# Also patch desktop_shell.js if it has BrowserWindow references
	local shell_js='app.asar.contents/desktop_shell.js'
	if [[ -f $shell_js ]]; then
		sed -i 's/frame:!1/frame:true/g' "$shell_js"
		sed -i 's/frame:!0/frame:true/g' "$shell_js"

		# Show the app menu dropdown and recents buttons on Linux. They are gated
		# by a minified flag like rA="win32"===e.platform; make it true off macOS.
		if node - "$shell_js" << 'EOFSHELLPLATFORM'
const fs = require('fs');
const file = process.argv[2];
const code = fs.readFileSync(file, 'utf8');
const gate = /\b([\w$]+)="win32"===([\w$]+)\.platform\b/;
if (!gate.test(code)) process.exit(3);
fs.writeFileSync(file, code.replace(gate, '$1="darwin"!==$2.platform'));
EOFSHELLPLATFORM
		then
			record_patch shell-platform-check optional applied
		else
			record_patch shell-platform-check optional missing
		fi
	else
		record_patch shell-platform-check optional missing
	fi

	# Inject CSS to hide Windows caption buttons (minimize/maximize/close)
	# but keep the app menu dropdown button visible on Linux
	local shell_html='app.asar.contents/shell.html'
	if [[ -f $shell_html ]]; then
		sed -i 's|</head>|<style>\
#__MINIMIZE_CAPTION_BUTTON__,\
#__MAXIMIZE_CAPTION_BUTTON__,\
#__CLOSE_CAPTION_BUTTON__ { display: none !important; }\
</style>\
</head>|' "$shell_html"
	fi
	if grep -q '#__CLOSE_CAPTION_BUTTON__ { display: none' "$shell_html" 2>/dev/null; then
		record_patch caption-buttons optional applied
	else
		record_patch caption-buttons optional missing
	fi

	# ---- Update package.json ----
	echo 'Modifying package.json to load frame fix...'
	node -e "
const fs = require('fs');
const pkg = require('./app.asar.contents/package.json');
pkg.originalMain = pkg.main;
pkg.main = 'frame-fix-entry.js';
pkg.desktopName = '$FIGMA_APP_ID.desktop';
fs.writeFileSync('./app.asar.contents/package.json', JSON.stringify(pkg, null, 2));
console.log('Updated package.json: main entry set to frame-fix-entry.js');
"

	# ---- Create stub native modules ----
	echo 'Creating stub native modules...'

	# Stub bindings.node - replace the require with our JS stub
	cp "$project_root/scripts/figma-native-stub.js" \
		app.asar.contents/figma-native-stub.js || exit 1

	# Copy the font-enum implementation (pure JS port of desktop_rust font APIs).
	# Excludes the tests/ subdirectory which is dev-only.
	mkdir -p app.asar.contents/font-enum || exit 1
	for js_file in "$project_root"/scripts/font-enum/*.js; do
		[[ -f $js_file ]] || continue
		cp "$js_file" app.asar.contents/font-enum/ || exit 1
	done

	# Patch main.js to load our stub instead of the native .node files
	echo 'Patching native module loading in main.js...'
	if [[ -f $main_js ]]; then
		# Replace require("./bindings.node") with require("./figma-native-stub.js")
		sed -i 's|require("./bindings.node")|require("./figma-native-stub.js")|g' "$main_js"
		# Replace require("../build/Debug/bindings.node") with require("./figma-native-stub.js")
		sed -i 's|require("../build/Debug/bindings.node")|require("./figma-native-stub.js")|g' "$main_js"
		# Replace require("../build/Release/bindings.node") with require("./figma-native-stub.js")
		sed -i 's|require("../build/Release/bindings.node")|require("./figma-native-stub.js")|g' "$main_js"
		# Replace require("./desktop_rust.node") with require("./figma-native-stub.js").desktop_rust
		sed -i 's|require("./desktop_rust.node")|require("./figma-native-stub.js").desktop_rust|g' "$main_js"
		# Replace require("../rust/desktop_rust.node") with require("./figma-native-stub.js").desktop_rust
		sed -i 's|require("../rust/desktop_rust.node")|require("./figma-native-stub.js").desktop_rust|g' "$main_js"
	fi

	# Also patch bindings_worker.js - runs as a utility process for font enumeration
	local worker_js="$app_staging_dir/app.asar.contents/bindings_worker.js"
	if [[ -f $worker_js ]]; then
		echo 'Patching native module loading in bindings_worker.js...'
		sed -i 's|require("./desktop_rust.node")|require("./figma-native-stub.js").desktop_rust|g' "$worker_js"
		sed -i 's|require("../rust/desktop_rust.node")|require("./figma-native-stub.js").desktop_rust|g' "$worker_js"
	fi
	local js
	for js in "$main_js" "$worker_js"; do
		if [[ -f $js ]] && grep -q 'require("./figma-native-stub.js")' "$js" \
			&& ! grep -qE 'require\("[^"]*\.node"\)' "$js"; then
			record_patch "native-modules:${js##*/}" required applied
		else
			record_patch "native-modules:${js##*/}" required missing
		fi
	done

	# Figma 126.10+ swaps all native bindings for empty stubs on Linux in main.js
	echo 'Removing Linux native bindings gate...'
	sed -i 's|=process.platform==="linux"\|\|process.env.NODE_ENV==="test";|=process.env.NODE_ENV==="test";|' "$main_js"
	if grep -qE 'process\.platform==="linux"\|\|process\.env\.NODE_ENV==="test"' "$main_js"; then
		record_patch linux-bindings-gate required missing
	else
		record_patch linux-bindings-gate required applied
	fi

	# Figma 126.10+ also returns empty fonts on Linux in bindings_worker.js
	echo 'Removing Linux empty-fonts early return...'
	for js in "$main_js" "$worker_js"; do
		[[ -f $js ]] && sed -i 's|if(process.platform==="linux")return{getFonts:()=>"{}",|if(!1)return{getFonts:()=>"{}",|g' "$js"
	done
	if grep -qE 'process\.platform==="linux"\)return\{getFonts' "$main_js" "$worker_js"; then
		record_patch linux-empty-fonts required missing
	else
		record_patch linux-empty-fonts required applied
	fi

	cd "$project_root" || exit 1
	report_patches
	echo 'Patching complete'
	section_footer 'Patching app.asar'
}

finalize_app_asar() {
	section_header 'Finalizing app.asar'

	cd "$app_staging_dir" || exit 1

	echo 'Repacking app.asar...'
	"$asar_exec" pack app.asar.contents app.asar || exit 1
	echo 'app.asar repacked'

	# Ensure unpacked directory has our stubs
	mkdir -p "$app_staging_dir/app.asar.unpacked" || exit 1

	# Copy the cursor dropper assets if they exist in unpacked
	if [[ -d "$figma_extract_dir/lib/net45/resources/app.asar.unpacked/assets" ]]; then
		mkdir -p "$app_staging_dir/app.asar.unpacked/assets" || exit 1
		cp -r "$figma_extract_dir/lib/net45/resources/app.asar.unpacked/assets/"* \
			"$app_staging_dir/app.asar.unpacked/assets/" 2>/dev/null || true
	fi

	cd "$project_root" || exit 1
	section_footer 'Finalizing app.asar'
}

#===============================================================================
# Staging Functions
#===============================================================================

stage_electron() {
	section_header 'Staging Electron'

	echo 'Copying chosen Electron installation to staging area...'
	mkdir -p "$app_staging_dir/node_modules/" || exit 1
	local electron_dir_name
	electron_dir_name=$(basename "$chosen_electron_module_path")
	echo "Copying from $chosen_electron_module_path to $app_staging_dir/node_modules/"
	cp -a "$chosen_electron_module_path" "$app_staging_dir/node_modules/" || exit 1

	local staged_electron_bin="$app_staging_dir/node_modules/$electron_dir_name/dist/electron"
	if [[ -f $staged_electron_bin ]]; then
		echo "Setting executable permission on staged Electron binary: $staged_electron_bin"
		chmod +x "$staged_electron_bin" || exit 1
	else
		echo "Warning: Staged Electron binary not found at expected path: $staged_electron_bin"
	fi

	# Copy Electron resources (locale files etc.)
	local electron_resources_src="$chosen_electron_module_path/dist/resources"
	electron_resources_dest="$app_staging_dir/node_modules/$electron_dir_name/dist/resources"
	if [[ -d $electron_resources_src ]]; then
		echo 'Copying Electron locale resources...'
		mkdir -p "$electron_resources_dest" || exit 1
		cp -a "$electron_resources_src"/* "$electron_resources_dest/" || exit 1
		echo 'Electron locale resources copied'
	else
		echo "Warning: Electron resources directory not found at $electron_resources_src"
	fi

	section_footer 'Staging Electron'
}

process_icons() {
	section_header 'Icon Processing'

	local magick_cmd
	if ! magick_cmd=$(command -v magick || command -v convert); then
		echo 'ImageMagick (magick or convert) is required for icon processing' >&2
		exit 1
	fi

	cd "$work_dir" || exit 1

	# Figma.exe carries the app icon in every input, installer or nupkg alike.
	local exe_path="$figma_extract_dir/lib/net45/Figma.exe"
	echo "Extracting the app icon from $exe_path..."
	if ! wrestool -x -t 14 "$exe_path" -o figma.ico; then
		echo "Failed to extract the icon resource from $exe_path" >&2
		exit 1
	fi
	if ! "$magick_cmd" figma.ico figma_icon.png; then
		echo 'Failed to convert figma.ico to PNG' >&2
		exit 1
	fi
	if ! any_file_exists figma_icon*.png; then
		echo "No icon images were extracted from $exe_path" >&2
		exit 1
	fi

	# Tray icons live in Electron's resources directory, made opaque so they
	# stay visible on Linux panels.
	local tray_src="$app_staging_dir/app.asar.contents/assets/tray"
	if ! any_file_exists "$tray_src"/icon*.png; then
		echo "No tray icons found in $tray_src" >&2
		exit 1
	fi
	local icon_file
	for icon_file in "$tray_src"/icon*.png; do
		if ! "$magick_cmd" "$icon_file" -channel A -fx 'a>0?1:0' +channel \
			"PNG32:$electron_resources_dest/${icon_file##*/}"; then
			echo "Failed to process tray icon $icon_file" >&2
			exit 1
		fi
	done
	echo 'Tray icons processed'

	cd "$project_root" || exit 1
	section_footer 'Icon Processing'
}

copy_locale_files() {
	echo 'Copying Figma locale JSON files to Electron resources directory...'
	local i18n_src="$app_staging_dir/app.asar.contents/i18n"
	if [[ -d $i18n_src ]]; then
		mkdir -p "$electron_resources_dest/i18n" || exit 1
		cp "$i18n_src/"*.json "$electron_resources_dest/i18n/" || exit 1
		echo 'Figma locale JSON files copied'
	else
		echo "Warning: Figma i18n directory not found"
	fi

	echo "app.asar processed and staged in $app_staging_dir"
}

#===============================================================================
# Packaging Functions
#===============================================================================

run_packaging() {
	section_header 'Call Packaging Script'

	local output_path=''
	local script_name file_pattern pkg_file

	case "$build_format" in
		deb)
			script_name='build-deb-package.sh'
			file_pattern="${PACKAGE_NAME}_${version}_${architecture}.deb"
			;;
		rpm)
			script_name='build-rpm-package.sh'
			file_pattern="${PACKAGE_NAME}-${version}*.rpm"
			;;
		appimage)
			script_name='build-appimage.sh'
			file_pattern="${PACKAGE_NAME}-${version}-${architecture}.AppImage"
			;;
	esac

	if [[ $build_format == 'deb' || $build_format == 'rpm' ]]; then
		echo "Calling ${build_format^^} packaging script for $architecture..."
		chmod +x "scripts/$script_name" || exit 1
		if ! "scripts/$script_name" \
			"$version" "$architecture" "$work_dir" "$app_staging_dir" \
			"$PACKAGE_NAME" "$MAINTAINER" "$DESCRIPTION"; then
			echo "${build_format^^} packaging script failed." >&2
			exit 1
		fi

		pkg_file=$(find "$work_dir" -maxdepth 1 -name "$file_pattern" | head -n 1)
		echo "${build_format^^} Build complete!"
		if [[ -n $pkg_file && -f $pkg_file ]]; then
			output_path="./$(basename "$pkg_file")"
			mv "$pkg_file" "$output_path" || exit 1
			echo "Package created at: $output_path"
		else
			echo "Warning: Could not determine final .${build_format} file path."
			output_path='Not Found'
		fi

	elif [[ $build_format == 'appimage' ]]; then
		echo "Calling AppImage packaging script for $architecture..."
		chmod +x scripts/build-appimage.sh || exit 1
		if ! scripts/build-appimage.sh \
			"$version" "$architecture" "$work_dir" "$app_staging_dir" "$PACKAGE_NAME"; then
			echo 'AppImage packaging script failed.' >&2
			exit 1
		fi

		local appimage_file
		appimage_file=$(find "$work_dir" -maxdepth 1 -name "${PACKAGE_NAME}-${version}-${architecture}.AppImage" | head -n 1)
		echo 'AppImage Build complete!'
		if [[ -n $appimage_file && -f $appimage_file ]]; then
			output_path="./$(basename "$appimage_file")"
			mv "$appimage_file" "$output_path" || exit 1
			echo "Package created at: $output_path"
		else
			echo 'Warning: Could not determine final .AppImage file path.'
			output_path='Not Found'
		fi
	fi

	# Store for print_next_steps
	final_output_path="$output_path"
}

cleanup_build() {
	section_header 'Cleanup'
	if [[ $perform_cleanup != true ]]; then
		echo "Skipping cleanup of intermediate build files in $work_dir."
		return
	fi

	echo "Cleaning up intermediate build files in $work_dir..."
	if rm -rf "$work_dir"; then
		echo "Cleanup complete ($work_dir removed)."
	else
		echo 'Cleanup command failed.'
	fi
}

print_next_steps() {
	echo -e '\n\033[1;34m====== Next Steps ======\033[0m'

	case "$build_format" in
		deb|rpm)
			if [[ $final_output_path != 'Not Found' && -e $final_output_path ]]; then
				local pkg_type install_cmd alt_cmd
				if [[ $build_format == 'deb' ]]; then
					pkg_type='Debian'
					install_cmd="sudo apt install $final_output_path"
					alt_cmd="sudo dpkg -i $final_output_path"
				else
					pkg_type='RPM'
					install_cmd="sudo dnf install $final_output_path"
					alt_cmd="sudo rpm -i $final_output_path"
				fi
				echo -e "To install the $pkg_type package, run:"
				echo -e "   \033[1;32m$install_cmd\033[0m"
				echo -e "   (or \`$alt_cmd\`)"
			else
				echo -e "${build_format^^} package file not found. Cannot provide installation instructions."
			fi
			;;
		appimage)
			if [[ $final_output_path != 'Not Found' && -e $final_output_path ]]; then
				echo -e "AppImage created at: \033[1;36m$final_output_path\033[0m"
				echo -e "\nTo run:"
				echo -e "   \033[1;32mchmod +x $final_output_path && $final_output_path\033[0m"
			else
				echo -e 'AppImage file not found. Cannot provide usage instructions.'
			fi
			;;
	esac

	echo -e '\033[1;34m======================\033[0m'
}

#===============================================================================
# Main Execution
#===============================================================================

main() {
	# Phase 1: Setup
	detect_architecture
	detect_distro
	check_system_requirements
	parse_arguments "$@"

	check_dependencies
	setup_work_directory
	setup_nodejs

	# Phase 2: Download and extract Figma
	resolve_figma_version
	download_figma_installer

	# Phase 3: Detect Figma's Electron version, then install matching Electron
	# Order matters: setup_electron_asar must run AFTER download_figma_installer
	# so we can read Figma.exe to learn which Electron version it ships with.
	detect_electron_version
	setup_electron_asar

	# Phase 4: Patch and prepare
	extract_app_asar
	patch_app_asar
	finalize_app_asar
	stage_electron
	process_icons
	copy_locale_files

	cd "$project_root" || exit 1

	# Phase 4: Package
	run_packaging

	# Phase 5: Cleanup and finish
	cleanup_build

	echo 'Build process finished.'
	print_next_steps
}

# Run main with all script arguments
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
	main "$@"
fi
