{
  inputs = {
    Unalix = {
      url = "github:AmanoTeam/Unalix";
      flake = false;
    };
    ca-bundle = {
      url = "git+https://github.com/bagder/ca-bundle";
      flake = false;
    };
    clearurls-rules = {
      url = "git+https://gitlab.com/ClearURLs/rules";
      flake = false;
    };
  };

  outputs = _: { };
}
