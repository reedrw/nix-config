{ pkgs, python3Packages, util, ... }:

let
  sources = (util.importFlake ./sources).inputs;

  src = pkgs.runCommand "Unalix-src" {
    nativeBuildInputs = [ pkgs.gron ];
  } ''
    cp -r ${sources.Unalix} source
    chmod -R u+w source
    cp ${sources.ca-bundle}/ca-bundle.crt source/unalix/package_data/ca/ca-bundle.crt

    ${pkgs.python3}/bin/python3 -c '
      import json, sys
      with open(sys.argv[1]) as f, open(sys.argv[2], "w") as o:
        o.write(json.dumps(json.load(f), indent=4))
    ' ${sources.clearurls-rules}/data.min.json source/unalix/package_data/rulesets/data.min.json

    # \c isn't supported by python `re`; very few rules use it, so drop them.
    gron source/unalix/package_data/rulesets/data.min.json | grep -v '\\\\c' | gron -u > data.json
    mv data.json source/unalix/package_data/rulesets/data.min.json
    mv source "$out"
  '';
in
python3Packages.buildPythonPackage {
  name = "Unalix";
  inherit src;

  pyproject = true;

  build-system = [
    python3Packages.setuptools
  ];

  doCheck = false;
}
