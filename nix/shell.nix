{
  perSystem = {pkgs, ...}: {
    devShells.default = pkgs.mkShell {
      packages = [
        pkgs.nodejs_24
        (pkgs.callPackage ./seven-zip.nix {})
        pkgs.imagemagick
        pkgs.icoutils
        pkgs.curl
        pkgs.wget
        pkgs.dpkg
        pkgs.rpm
        pkgs.shellcheck
        pkgs.actionlint
        pkgs.jq
        pkgs.openssl
        pkgs.gnumake
        pkgs.git
        pkgs.gh
      ];
    };

    formatter = pkgs.alejandra;
  };
}
