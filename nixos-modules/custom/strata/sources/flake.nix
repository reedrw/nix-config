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
      url = "github:clothespin/qwen4-35b-a3b-looping-fix/a91ef31fd302b30e0a267144fa1b581fb4da23c2";
      flake = false;
    };
    gfx1031Fork = {
      url = "github:Kickskii/Strata-gfx1031-fork/42e8b41280aafc6976f1218a01303176905640b5";
      flake = false;
    };
  };

  outputs = _: { };
}
