{
  description = "Development shell for rpx-update";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { nixpkgs, ... }: {
    devShells = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ] (system:
      let
        pkgs = nixpkgs.legacyPackages.${system};
      in {
        default = pkgs.mkShellNoCC {
          packages = with pkgs; [
            bashInteractive
            coreutils
            diffutils
            exiftool
            findutils
            gnugrep
            jq
            shellcheck
            util-linux
          ];
        };
      });
  };
}
