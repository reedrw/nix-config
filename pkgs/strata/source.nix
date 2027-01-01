# The pinned upstream Strata tree the strata-* packages build from; a fork is
# an overrideAttrs `src` on the package.
{ fetchFromGitHub }:
fetchFromGitHub {
  owner = "Niko1221";
  repo = "Strata";
  rev = "b931c30634583e5db46bb8ef95433b13d588c249";
  hash = "sha256-CrFsUtgkAO+4nJaK8qmbHR/BJwGeBe1PYmaVI3nG9Dg=";
}
