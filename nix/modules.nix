{
  self,
  inputs,
  ...
}: let
  keyed = class: install: let
    module = {
      key = "github:stubbedev/figma-linux#${class}.figma-desktop";
      imports = [(figmaModule install)];
    };
  in {
    figma-desktop = module;
    default = module;
  };

  figmaModule = install: {
    config,
    lib,
    pkgs,
    ...
  }: let
    cfg = config.programs.figma-desktop;
  in {
    options.programs.figma-desktop = {
      enable = lib.mkEnableOption "Figma Desktop with its desktop entry, icons and figma:// link handling";

      package = lib.mkOption {
        type = lib.types.package;
        default = self.packages.${pkgs.stdenv.hostPlatform.system}.figma-desktop;
        defaultText = lib.literalExpression "figma-linux.packages.\${system}.figma-desktop";
        description = "The Figma Desktop package. The default is built with Figma's unfree license allowed, so the consuming nixpkgs needs no unfree configuration.";
      };
    };

    config = lib.mkIf cfg.enable (install cfg.package {
      "x-scheme-handler/figma" = "figma-desktop.desktop";
    });
  };
in {
  flake.nixosModules = keyed "nixosModules" (package: mimeDefaults: {
    environment.systemPackages = [package];
    xdg.mime.defaultApplications = mimeDefaults;
  });

  flake.homeModules = keyed "homeModules" (package: mimeDefaults: {
    home.packages = [package];
    xdg.mimeApps.defaultApplications = mimeDefaults;
  });

  perSystem = {system, ...}: {
    checks.nixos-module = let
      nixos = inputs.nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          self.nixosModules.default
          self.nixosModules.figma-desktop
          {
            programs.figma-desktop.enable = true;
            boot.isContainer = true;
            system.stateVersion = "25.11";
          }
        ];
      };
      inherit (nixos.config) environment xdg;
    in
      assert builtins.elem self.packages.${system}.figma-desktop environment.systemPackages;
      assert xdg.mime.defaultApplications."x-scheme-handler/figma" == "figma-desktop.desktop";
        nixos.config.system.build.toplevel;
  };
}
