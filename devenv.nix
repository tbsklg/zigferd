{
  pkgs,
  lib,
  config,
  inputs,
  ...
}:

let
  # Upstream has no flake.nix, so build it from source (assumes build.zig).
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
  # https://devenv.sh/basics/
  env.GREET = "devenv";

  # https://devenv.sh/packages/
  packages = [
    pkgs.git
    pkgs.python3 # serves web/ locally: python3 -m http.server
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

  # https://devenv.sh/languages/
  # languages.rust.enable = true;

  # https://devenv.sh/processes/
  # processes.dev.exec = "${lib.getExe pkgs.watchexec} -n -- ls -la";

  # https://devenv.sh/services/
  # services.postgres.enable = true;

  # https://devenv.sh/scripts/
  scripts.hello.exec = ''
    echo hello from $GREET
  '';

  # https://devenv.sh/basics/
  enterShell = ''
    hello         # Run scripts directly
    git --version # Use packages
  '';

  # https://devenv.sh/tasks/
  # tasks = {
  #   "myproj:setup".exec = "mytool build";
  #   "devenv:enterShell".after = [ "myproj:setup" ];
  # };

  # https://devenv.sh/tests/
  enterTest = ''
    echo "Running tests"
    git --version | grep --color=auto "${pkgs.git.version}"
  '';

  # https://devenv.sh/git-hooks/
  git-hooks.hooks.zigfmt = {
    enable = true;
    name = "zig fmt";
    entry = "zig fmt";
    files = "\\.zig$";
  };

  # See full reference at https://devenv.sh/reference/options/

    # devenv.sh/languages/
  languages = {
    zig.enable = true;
    zig.version = "0.17.1";
  };
}
