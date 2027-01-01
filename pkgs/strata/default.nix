# The Strata suite, built from one pinned source (source.nix): the Qwen engine,
# the NemoChonk engine, the Terminal and the picture reader. Callers override the
# attributes they want — e.g. a hardware target swaps rocmPackages/gpuTargets.
{ callPackage }:
let
  source = callPackage ./source.nix { };
in
{
  engine = callPackage ./engine.nix { inherit source; };
  engine-nemochonk = callPackage ./engine-nemochonk.nix { inherit source; };
  terminal = callPackage ./terminal.nix { inherit source; };
  vision = callPackage ./vision.nix { inherit source; };
}
