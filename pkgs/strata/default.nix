# The Strata suite, built from one pinned source (source.nix): the engine, the
# Terminal and the picture reader. Callers override the attributes they want —
# e.g. a fork swaps engine's `src`/`version` with an overrideAttrs.
{ callPackage }:
let
  source = callPackage ./source.nix { };
in
{
  engine = callPackage ./engine.nix { inherit source; };
  terminal = callPackage ./terminal.nix { inherit source; };
  vision = callPackage ./vision.nix { inherit source; };
}
