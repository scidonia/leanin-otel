{
  description = "leanin-otel — OpenTelemetry for LeanIn programs";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { nixpkgs, ... }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in {
      devShells = forAllSystems (pkgs:
        let
          # The official Lean 4.35.0 binary release, matching `lean-toolchain`.
          leanRelease = {
            x86_64-linux = {
              suffix = "linux";
              hash = "sha256-colZekRUMkbJInuMrlAXZ+CVzhf21Ei5X8So3Jcmj20=";
            };
            aarch64-linux = {
              suffix = "linux_aarch64";
              hash = "sha256-yPD4o5IOg5cYsTQ+Z4H9gKPpsQJPvNcHjrMPVOgGsCg=";
            };
          }.${pkgs.stdenv.hostPlatform.system};

          lean4 = pkgs.stdenv.mkDerivation {
            pname = "lean4";
            version = "4.35.0";
            src = pkgs.fetchurl {
              url = "https://releases.lean-lang.org/lean4/v4.35.0/lean-4.35.0-${leanRelease.suffix}.tar.zst";
              inherit (leanRelease) hash;
            };
            nativeBuildInputs = [ pkgs.autoPatchelfHook pkgs.zstd ];
            buildInputs = [ pkgs.stdenv.cc.cc.lib pkgs.zlib ];
            sourceRoot = "lean-4.35.0-${leanRelease.suffix}";
            unpackPhase = ''
              tar --zstd -xf $src
            '';
            dontStrip = true;
            installPhase = ''
              mkdir -p $out
              cp -a ./. $out/
            '';
          };

          niceLean = pkgs.writeShellScriptBin "lean" ''
            if [ "''${LEANIN_LEAN_NICE:-1}" = "0" ]; then exec ${lean4}/bin/lean "$@"; fi
            exec ${pkgs.coreutils}/bin/nice -n 19 ${lean4}/bin/lean "$@"
          '';
          niceLake = pkgs.writeShellScriptBin "lake" ''
            if [ "''${LEANIN_LEAN_NICE:-1}" = "0" ]; then exec ${lean4}/bin/lake "$@"; fi
            exec ${pkgs.coreutils}/bin/nice -n 19 ${lean4}/bin/lake "$@"
          '';
        in {
          default = pkgs.mkShell {
            name = "leanin-otel";
            packages = [
              niceLean
              niceLake
              lean4
              pkgs.git
              pkgs.coreutils
              pkgs.zstd
              pkgs.libuv
              pkgs.libuv.dev
              pkgs.go
              pkgs.stdenv.cc
              pkgs.bash
              pkgs.openssl
              pkgs.openssl.dev
              pkgs.pkg-config
              pkgs.python3
            ];
            shellHook = ''
              unset -f lake lean
              case "$(command -v lean)" in
                ${niceLean}/bin/lean) ;;
                *) printf 'leanin-otel: lean resolves to %s, not the wrapper %s\n' \
                     "$(command -v lean)" "${niceLean}/bin/lean" >&2 ;;
              esac
              printf 'leanin-otel: %s\n' "$(lean --version)"
            '';
          };
        });
    };
}
