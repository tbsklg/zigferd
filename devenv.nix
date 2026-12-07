{
  pkgs,
  inputs,
  ...
}:

let
  git-native-issuez = inputs.git-native-issuez.packages.${pkgs.stdenv.system}.default;
in
{
  languages.zig = {
    enable = true;
    version = "0.17.1";
  };

  packages = [
    pkgs.git
    pkgs.python3
    git-native-issuez
  ];

  processes = {
    wasm.exec = "zig build wasm --watch";
    web.exec = "python3 -m http.server 8000 --directory web";
  };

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
