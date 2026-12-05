{
  pkgs,
  config,
  inputs,
  ...
}:

let
  # Upstream has no flake.nix, so build it from source.
  git-native-issuez = pkgs.stdenv.mkDerivation {
    pname = "git-native-issuez";
    version = "unstable";
    src = inputs.git-native-issuez;
    nativeBuildInputs = [ config.languages.zig.package ];
    dontConfigure = true;
    dontInstall = true;
    buildPhase = ''
      export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
      zig build -Doptimize=ReleaseSafe --prefix $out
    '';
  };
in
{
  languages.zig = {
    enable = true;
    version = "0.17.1";
  };

  packages = [
    pkgs.git
    pkgs.python3 # serves web/: python3 -m http.server
    git-native-issuez # `git issue`, see AGENTS.md
  ];

  # Generates .mcp.json so Claude Code starts the git-issue MCP server.
  claude.code = {
    enable = true;
    mcpServers.git-issue = {
      type = "stdio";
      command = "${git-native-issuez}/bin/git-issue";
      args = [ "mcp" ];
    };
  };

  git-hooks.hooks.zigfmt = {
    enable = true;
    name = "zig fmt";
    entry = "zig fmt";
    files = "\\.zig$";
  };

  enterTest = ''
    zig build test --summary all
  '';
}
