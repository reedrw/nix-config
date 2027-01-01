# The pinned upstream Strata tree the strata-* packages build from. The fork a
# host runs is hardware-specific, so it is the consumer's responsibility: a host
# overrides the packages' `src` (and `version`) with its own fork, the way
# nixos-desktop pins NoTensorStrata for its RDNA2 card.
{ fetchFromGitHub }:
fetchFromGitHub {
  owner = "Niko1221";
  repo = "Strata";
  rev = "b931c30634583e5db46bb8ef95433b13d588c249";
  hash = "sha256-CrFsUtgkAO+4nJaK8qmbHR/BJwGeBe1PYmaVI3nG9Dg=";
}
