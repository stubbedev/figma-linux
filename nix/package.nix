{inputs, ...}: let
  source = inputs.nixpkgs.lib.importJSON ./source.json;
  figmaDesktop = pkgs:
    pkgs.callPackage ./figma-desktop.nix {
      inherit source;
      electron = pkgs."electron_${pkgs.lib.versions.major source.electron}";
      sevenZip = pkgs.callPackage ./seven-zip.nix {};
    };
in {
  flake.overlays.default = final: _: {figma-desktop = figmaDesktop final;};

  perSystem = {
    pkgs,
    system,
    ...
  }: {
    _module.args.pkgs = import inputs.nixpkgs {
      inherit system;
      config.allowUnfreePredicate = pkg: inputs.nixpkgs.lib.getName pkg == "figma-desktop";
    };

    packages = rec {
      figma-desktop = figmaDesktop pkgs;
      default = figma-desktop;
    };
  };
}
