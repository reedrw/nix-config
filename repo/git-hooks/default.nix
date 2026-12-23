{ pkgs, lib, ... }:

{
  pre-commit.settings = {
    hooks = {
      trim-trailing-whitespace.enable = true;
      shellcheck = {
        enable = true;
        args = [ "--exclude=SC1008" ];
        excludes = [ "\\.zsh$" ];
      };
      statix.enable = true;
      deadnix.enable = true;
      no-empty-module-arg = {
        enable = true;
        name = "no-empty-module-arg";
        description = "ban a bare `_:` at the top of nix files";
        entry = lib.getExe <| pkgs.writeNixShellScript "no-empty-module-arg" (
          builtins.readFile ./no-empty-module-arg.sh
        );
        files = "\\.nix$";
        language = "system";
      };
      no-rec = {
        enable = true;
        name = "no-rec";
        description = "ban the `rec` keyword in nix files";
        entry = lib.getExe <| pkgs.writeNixShellScript "no-rec" (
          builtins.readFile ./no-rec.sh
        );
        files = "\\.nix$";
        language = "system";
      };
    };
  };
}
