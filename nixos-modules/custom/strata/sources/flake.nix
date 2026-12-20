# The Strata source, pinned to the v0.2.34 tag (Terminal 0.2.34, engine
# 0.1.84): the release whose engine carries the GSQ-RCO kernels (0.1.76+) and
# the Qwen4 kquant pairs (0.1.81+), and whose Terminal knows the ISTA-DASLab
# builds. Source-only (flake = false): the strata module builds the engine,
# the picture reader and the Terminal from this tree.
#
# NoTensorStrata (release-20261219, engine 0.1.70) — the
# RDNA2-tuned fork, pinned for the A/B experiment on nixos-desktop (RX 6800
# XT, gfx1030). Not the default variant; nixos-desktop sets engineVariant.
{
  inputs = {
    strata = {
      url = "github:Niko1221/Strata/eb6613fa60b2cf8ce565bd240950988ff67baf22";
      flake = false;
    };
    NoTensorStrata = {
      url = "github:fgroo/NoTensorStrata/411d2de266b6dcbd1852c283618e2f470fd17661";
      flake = false;
    };
  };

  outputs = _: { };
}