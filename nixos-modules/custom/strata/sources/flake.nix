# The Strata source, pinned to the v0.2.34 tag (Terminal 0.2.34, engine
# 0.1.84): the release whose engine carries the GSQ-RCO kernels (0.1.76+) and
# the Qwen4 kquant pairs (0.1.81+), and whose Terminal knows the ISTA-DASLab
# builds. Source-only (flake = false): the strata module builds the engine,
# the picture reader and the Terminal from this tree.
{
  inputs = {
    strata = {
      url = "github:Niko1221/Strata/eb6613fa60b2cf8ce565bd240950988ff67baf22";
      flake = false;
    };
  };

  outputs = _: { };
}