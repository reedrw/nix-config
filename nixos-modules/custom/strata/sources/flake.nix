{
  inputs = {
    strata = {
      url = "github:Niko1221/Strata/b931c30634583e5db46bb8ef95433b13d588c249";
      flake = false;
    };
    NoTensorStrata = {
      url = "github:fgroo/NoTensorStrata/8ecb60a546302d073be7fbe50e10ebc3e9cddf4a";
      flake = false;
    };
    loopingFix = {
      url = "github:clothespin/qwen4-35b-a3b-looping-fix";
      flake = false;
    };
  };

  outputs = _: { };
}
