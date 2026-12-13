{
  lib,
  stdenvNoCC,
  fetchurl,
  electron,
  asar,
  nodejs,
  imagemagick,
  icoutils,
  sevenZip,
  copyDesktopItems,
  makeDesktopItem,
  runtimeShell,
  xdpyinfo,
  coreutils,
  source,
}:
assert lib.versions.major electron.version == lib.versions.major source.electron; let
  nupkgName = "Figma-${source.version}-full.nupkg";
  buildScripts = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.difference (lib.fileset.unions [../build.sh ../scripts]) (
      lib.fileset.unions [../scripts/tests ../scripts/font-enum/tests]
    );
  };
in
  stdenvNoCC.mkDerivation {
    pname = "figma-desktop";
    inherit (source) version;

    src = fetchurl {
      inherit (source) url hash;
      name = nupkgName;
    };

    dontUnpack = true;
    dontPatchELF = true;
    dontStrip = true;

    nativeBuildInputs = [
      asar
      nodejs
      imagemagick
      icoutils
      sevenZip
      copyDesktopItems
    ];

    buildPhase = ''
      runHook preBuild

      ln -s "$src" ${nupkgName}
      NODE_PATH=${asar}/lib/node_modules bash -c '
        source "$1/build.sh"
        project_root=$1
        work_dir=$PWD/work
        app_staging_dir=$work_dir/electron-app
        figma_extract_dir=$work_dir/figma-extract
        electron_resources_dest=$work_dir/resources
        asar_exec=$(command -v asar)
        mkdir -p "$app_staging_dir" "$electron_resources_dest" || exit 1

        extract_figma_nupkg "$PWD/$2"
        [[ $version == "$3" ]] || { echo "Figma package version $version does not match source.json ($3)" >&2; exit 1; }
        detect_electron_version
        [[ $electron_version == "$4" ]] || { echo "Figma ships Electron $electron_version, source.json pins $4" >&2; exit 1; }

        extract_app_asar
        patch_app_asar
        finalize_app_asar
        process_icons
        copy_locale_files
      ' build ${buildScripts} ${nupkgName} ${source.version} ${source.electron}

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      app=$out/libexec/figma-desktop
      mkdir -p "$app/resources" "$out/bin"
      for entry in ${electron.dist}/*; do
        case ''${entry##*/} in
          electron | resources) ;;
          *) ln -s "$entry" "$app/" ;;
        esac
      done
      cp ${electron.dist}/electron "$app/electron"
      substitute ${electron}/bin/electron "$app/electron-wrapped" \
        --replace-fail ${electron.dist}/electron "$app/electron"
      chmod +x "$app/electron-wrapped"

      cp -r work/electron-app/app.asar work/electron-app/app.asar.unpacked "$app/resources/"
      cp -r work/resources/. "$app/resources/"
      cp ${buildScripts}/scripts/launcher-common.sh "$app/"

      substitute ${./launcher.sh} "$out/bin/figma-desktop" \
        --subst-var-by shell ${runtimeShell} \
        --subst-var-by path ${lib.makeBinPath [xdpyinfo coreutils]} \
        --subst-var-by lib "$app"
      chmod +x "$out/bin/figma-desktop"

      for icon in work/figma_icon-*.png; do
        size=$(magick identify -format '%w' "$icon")
        install -Dm644 "$icon" "$out/share/icons/hicolor/''${size}x''${size}/apps/figma-desktop.png"
      done

      runHook postInstall
    '';

    desktopItems = [
      (makeDesktopItem {
        name = "figma-desktop";
        desktopName = "Figma";
        comment = "Figma Desktop for Linux";
        exec = "figma-desktop %u";
        icon = "figma-desktop";
        categories = ["Graphics" "Development"];
        mimeTypes = ["x-scheme-handler/figma"];
        startupWMClass = "Figma";
      })
    ];

    meta = {
      description = "Official Figma Desktop client repackaged and patched for Linux";
      homepage = "https://github.com/stubbedev/figma-linux";
      license = lib.licenses.unfree;
      sourceProvenance = [lib.sourceTypes.binaryNativeCode];
      platforms = ["x86_64-linux"];
      mainProgram = "figma-desktop";
    };
  }
