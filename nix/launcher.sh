#!/usr/bin/env bash
export PATH="@path@${PATH:+:$PATH}"

# shellcheck source=scripts/launcher-common.sh
source "@lib@/launcher-common.sh"

setup_logging || exit 1
setup_electron_env

log_message '--- Figma Desktop Launcher Start ---'
log_message "Timestamp: $(date)"
log_message "Arguments: $*"

if ! check_display; then
	log_message 'No display detected (TTY session)'
	echo 'Error: Figma Desktop requires a graphical desktop environment.' >&2
	exit 1
fi

detect_display_backend
build_electron_args 'nix' || exit 1
electron_args+=('@lib@/resources/app.asar')

log_message "Executing: @lib@/electron-wrapped ${electron_args[*]} $*"
exec '@lib@/electron-wrapped' "${electron_args[@]}" "$@" >> "$log_file" 2>&1
