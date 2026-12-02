{ pkgs }:
let
  version = "0.11.3";
  # SHA-256 sums published beside each archive on the GitHub release.
  releases = {
    x86_64-linux = {
      target = "linux-x64";
      hash = "sha256-NDCHnOYQkdmgF98fbiRZan01OXVgOeayFUNkOAxSb7g=";
    };
    aarch64-linux = {
      target = "linux-arm64";
      hash = "sha256-krOKNYQOJDZ93VNa2IClDp8IAwcXO8NpLUTZcDD/1v0=";
    };
    aarch64-darwin = {
      target = "darwin-arm64";
      hash = "sha256-+hwKvnWyUL2kpIq7KA+6YbCxT274iH3EPIs+2Vl1VLo=";
    };
  };
  release =
    releases.${pkgs.stdenv.hostPlatform.system}
      or (throw "nub ${version} has no release archive for ${pkgs.stdenv.hostPlatform.system}");
in
pkgs.stdenv.mkDerivation {
  pname = "nub";
  inherit version;
  src = pkgs.fetchurl {
    url = "https://github.com/nubjs/nub/releases/download/v${version}/nub-${release.target}.tar.gz";
    inherit (release) hash;
  };
  sourceRoot = ".";
  nativeBuildInputs = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.autoPatchelfHook ];
  buildInputs = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.stdenv.cc.cc.lib ];
  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -a bin runtime "$out/"
    runHook postInstall
  '';
  meta = {
    description = "All-in-one toolkit that runs TypeScript and package scripts on stock Node.js";
    homepage = "https://nubjs.com";
    license = pkgs.lib.licenses.mit;
    mainProgram = "nub";
    platforms = builtins.attrNames releases;
  };
}
