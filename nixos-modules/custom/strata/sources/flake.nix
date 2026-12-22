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
    loopingFix = {
      url = "github:clothespin/qwen4-35b-a3b-looping-fix/3d167ef4b6fd7b72064fce85e52a9e658cfee0ad";
      flake = false;
    };
  };

  outputs = _: { };
}
