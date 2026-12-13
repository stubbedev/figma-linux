#!/usr/bin/env bash

# Arguments passed from the main script
version="$1"
architecture="$2"
work_dir="$3"           # The top-level build directory (e.g., ./build)
app_staging_dir="$4"    # Directory containing the prepared app files
package_name="$5"

echo '--- Starting AppImage Build ---'
echo "Version: $version"
echo "Architecture: $architecture"
echo "Work Directory: $work_dir"
echo "App Staging Directory: $app_staging_dir"
echo "Package Name: $package_name"

component_id='io.github.nickvdp.figma-desktop-linux'
# Define AppDir structure path
appdir_path="$work_dir/${component_id}.AppDir"
rm -rf "$appdir_path"
mkdir -p "$appdir_path/usr/bin" || exit 1
mkdir -p "$appdir_path/usr/lib" || exit 1
mkdir -p "$appdir_path/usr/share/icons/hicolor/256x256/apps" || exit 1
mkdir -p "$appdir_path/usr/share/applications" || exit 1

echo 'Staging application files into AppDir...'
# Copy node_modules first to set up Electron directory structure
if [[ -d $app_staging_dir/node_modules ]]; then
	echo 'Copying node_modules from staging to AppDir...'
	cp -a "$app_staging_dir/node_modules" "$appdir_path/usr/lib/" || exit 1
fi

# Install app.asar in Electron's resources directory
resources_dir="$appdir_path/usr/lib/node_modules/electron/dist/resources"
mkdir -p "$resources_dir" || exit 1
if [[ -f $app_staging_dir/app.asar ]]; then
	cp -a "$app_staging_dir/app.asar" "$resources_dir/" || exit 1
fi
if [[ -d $app_staging_dir/app.asar.unpacked ]]; then
	cp -a "$app_staging_dir/app.asar.unpacked" "$resources_dir/" || exit 1
fi
echo 'Application files copied to Electron resources directory'

# Copy shared launcher library
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$appdir_path/usr/lib/figma-desktop" || exit 1
cp "$script_dir/launcher-common.sh" "$appdir_path/usr/lib/figma-desktop/" || exit 1
echo 'Shared launcher library copied'

# Ensure Electron is bundled
bundled_electron_path="$appdir_path/usr/lib/node_modules/electron/dist/electron"
echo "Checking for executable at: $bundled_electron_path"
if [[ ! -x $bundled_electron_path ]]; then
	echo 'Electron executable not found or not executable in staging area.' >&2
	exit 1
fi
chmod +x "$bundled_electron_path" || exit 1

# --- Create AppRun Script ---
echo 'Creating AppRun script...'
cat > "$appdir_path/AppRun" << 'EOF'
#!/usr/bin/env bash

# Find the location of the AppRun script
appdir=$(dirname "$(readlink -f "$0")")
appimage_path="$(readlink -f "$0")"
# If launched from mounted AppImage, APPIMAGE env var points to the actual .AppImage file
[[ -n $APPIMAGE ]] && appimage_path="$APPIMAGE"

# Source shared launcher library
source "$appdir/usr/lib/figma-desktop/launcher-common.sh"

# Setup logging and environment
setup_logging || exit 1
setup_electron_env

# Run desktop integration (non-blocking, errors are non-fatal)
integrate_appimage_desktop "$appdir" "$appimage_path" 2>/dev/null || true

# Detect display backend
if ! check_display; then
	echo 'Error: Figma Desktop requires a graphical desktop environment.' >&2
	exit 1
fi
detect_display_backend

# Log startup info
log_message '--- Figma Desktop AppImage Start ---'
log_message "Timestamp: $(date)"
log_message "Arguments: $@"
log_message "APPDIR: $appdir"
log_message "APPIMAGE: $appimage_path"

# Path to the bundled Electron executable and app
electron_exec="$appdir/usr/lib/node_modules/electron/dist/electron"
app_path="$appdir/usr/lib/node_modules/electron/dist/resources/app.asar"

# Build electron args (appimage mode adds --no-sandbox)
build_electron_args 'appimage' || exit 1

# Add app path LAST
electron_args+=("$app_path")

# Change to HOME directory before exec'ing Electron to avoid CWD permission issues
cd "$HOME" || exit 1

# Execute Electron
log_message "Executing: $electron_exec ${electron_args[*]} $*"
if [[ ${FIGMA_DEBUG:-0} == 1 ]]; then
	"$electron_exec" "${electron_args[@]}" "$@" 2>&1 | tee -a "$log_file"
else
	exec "$electron_exec" "${electron_args[@]}" "$@" >> "$log_file" 2>&1
fi
EOF
chmod +x "$appdir_path/AppRun" || exit 1
echo 'AppRun script created'

# --- Create Desktop Entry ---
echo 'Creating bundled desktop entry...'
cat > "$appdir_path/$component_id.desktop" << EOF
[Desktop Entry]
Name=Figma
Exec=AppRun %u
Icon=$component_id
Type=Application
Terminal=false
Categories=Graphics;
Comment=Figma Desktop for Linux
MimeType=x-scheme-handler/figma;
StartupWMClass=figma-desktop
X-AppImage-Version=$version
X-AppImage-Name=Figma Desktop
EOF
mkdir -p "$appdir_path/usr/share/applications" || exit 1
cp "$appdir_path/$component_id.desktop" "$appdir_path/usr/share/applications/" || exit 1
echo 'Desktop entry created'

# --- Copy Icons ---
echo 'Copying icons...'
# Find the best available icon (prefer 256x256)
icon_source_path=$(find "$work_dir" -maxdepth 1 -name "figma_*.png" -exec identify -format '%w %h %i\n' {} \; 2>/dev/null | awk '$1==256 && $2==256 {print $3; exit}')
if [[ -z $icon_source_path ]]; then
	# Fallback to the largest icon available
	icon_source_path=$(find "$work_dir" -maxdepth 1 -name "figma_*.png" -exec identify -format '%w %i\n' {} \; 2>/dev/null | sort -rn | head -1 | awk '{print $2}')
fi

if [[ -f $icon_source_path ]]; then
	cp "$icon_source_path" "$appdir_path/usr/share/icons/hicolor/256x256/apps/${component_id}.png" || exit 1
	cp "$icon_source_path" "$appdir_path/${component_id}.png" || exit 1
	cp "$icon_source_path" "$appdir_path/${component_id}" || exit 1
	cp "$icon_source_path" "$appdir_path/.DirIcon" || exit 1
	echo 'Icon copied to standard locations'
else
	echo "Warning: No icon found. AppImage icon might be missing."
fi

# --- Create AppStream Metadata ---
echo 'Creating AppStream metadata...'
metadata_dir="$appdir_path/usr/share/metainfo"
mkdir -p "$metadata_dir" || exit 1

cat > "$metadata_dir/${component_id}.appdata.xml" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>$component_id</id>
  <metadata_license>CC0-1.0</metadata_license>
  <project_license>LicenseRef-proprietary=https://www.figma.com/tos/</project_license>

  <name>Figma Desktop</name>
  <summary>Collaborative design tool for Linux</summary>

  <description>
    <p>
      Figma Desktop for Linux, repackaged from the official Figma Desktop Windows installer.
      Provides the full Figma design experience natively on Linux desktop environments.
    </p>
  </description>

  <launchable type="desktop-id">${component_id}.desktop</launchable>

  <url type="homepage">https://www.figma.com</url>
  <provides>
    <binary>AppRun</binary>
  </provides>

  <categories>
    <category>Graphics</category>
  </categories>

  <content_rating type="oars-1.1" />

  <releases>
    <release version="$version" date="$(date +%Y-%m-%d)">
      <description>
        <p>Version $version.</p>
      </description>
    </release>
  </releases>

</component>
EOF
echo "AppStream metadata created"

# --- Get verified, pinned appimagetool and Type-2 runtime ---
# shellcheck source=scripts/appimage-toolchain.sh
source "$script_dir/appimage-toolchain.sh"
prepare_appimage_tools "$architecture" "$work_dir" || exit 1

# --- Build AppImage ---
echo 'Building AppImage...'
output_filename="${package_name}-${version}-${architecture}.AppImage"
output_path="$work_dir/$output_filename"
export ARCH="$tool_arch"
echo "Using ARCH=$ARCH"

echo 'Building AppImage without update information'
if ! APPIMAGE_EXTRACT_AND_RUN=1 "$appimagetool_path" \
	--runtime-file "$runtime_path" "$appdir_path" "$output_path"; then
	echo "Failed to build AppImage using $appimagetool_path" >&2
	exit 1
fi

echo "AppImage built successfully: $output_path"
echo '--- AppImage Build Finished ---'

exit 0
