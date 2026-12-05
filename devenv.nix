{
  pkgs,
  config,
  inputs,
  ...
}:

let
  zig = config.languages.zig.package;

  # The Nix sandbox has no network, so fetch the Zig dependencies in a
  # fixed-output derivation first. Update outputHash when the input changes.
  git-native-issuez-deps = pkgs.stdenvNoCC.mkDerivation {
    name = "git-native-issuez-deps";
    src = inputs.git-native-issuez;
    nativeBuildInputs = [ zig ];
    dontConfigure = true;
    dontInstall = true;
    buildPhase = ''
      export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
      export SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt
      # Running build.zig fetches the lazy dependencies it asks for;
      # `--fetch=all` would also pull every transitive lazy dep (SDL, ...).
      zig build --help > /dev/null
      rm -rf zig-pkg/.tmp-*
      mv zig-pkg $out
    '';
    # patchShebangs would make the output reference bash in the store.
    dontFixup = true;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = "sha256-dyFzkGdwdbXST+Q1crJleu7//yJlMohgdpglMRUiGm4=";
  };

  # Upstream has no flake.nix, so build it from source.
  git-native-issuez = pkgs.stdenv.mkDerivation {
    pname = "git-native-issuez";
    version = "unstable";
    src = inputs.git-native-issuez;
    nativeBuildInputs = [ zig ];
    dontConfigure = true;
    dontInstall = true;
    buildPhase = ''
      export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-cache
      zig build -Doptimize=ReleaseSafe --system ${git-native-issuez-deps} --prefix $out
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
