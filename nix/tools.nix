{ pkgs }:
let
  nub = import ./nub.nix { inherit pkgs; };
in
{
  workflow = with pkgs; [
    git
    ripgrep
    jq
  ];
  nix = with pkgs; [
    nixfmt
    deadnix
    statix
  ];
  docs = pkgs.python3.withPackages (python: [ python.markdown ]);
  # TypeScript workspace tooling for packages/** (the docs site).
  # node runs everything; nub installs packages and runs scripts on that node;
  # tsc 7 type-checks and serves the editor language server (`tsc --lsp --stdio`);
  # biome formats and lints and serves its own language server (`biome lsp-proxy`).
  web = [
    pkgs.nodejs_24
    nub
    pkgs.typescript
    pkgs.biome
  ];
  interactive = with pkgs; [
    # The vendored pstack skill scripts run on bun. Project code uses nub and node.
    bun
    gh
    uv
    hyperfine
  ];
}
