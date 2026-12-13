# The Strata source, pinned to the rev nixos-desktop's trial ran (Terminal
# 0.2.28, engine 0.1.75.x). Source-only (flake = false): the strata module
# builds the engine, the picture reader and the Terminal from this tree.
{
  inputs = {
    strata = {
      url = "github:Niko1221/Strata/209be8e612f987e3f1ccb76f74e2dd16368106eb";
      flake = false;
    };
  };

  outputs = _: { };
}