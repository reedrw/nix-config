# The preparation tools the fetch+prepare script runs, wrapped as small
# commands. They are plain Python over the intact Strata source: each adds its
# own directory to sys.path and uses Strata's GGUF reader/writer and quantisers
# (tools/strata_gguf.py and friends), so all they need is the source tree and a
# Python with numpy and regex — no downloaded gguf-py, no conversion cache.
#
#   strata-qwen4-split    tools/qwen4_split_gguf.py — the 40-block trunk view
#   strata-iq-pack        tools/iq_pack.py — the expert-index pack (+ tokenizer)
#   strata-qwen4-mtp-rt   tools/qwen4_mtp_rt.py — the MTP drafter runtime, from
#                         the blk.40 draft layer inside a GSQ-RCO shard 1
#                         (--experts native)
#   strata-dflash2-pack   tools/dflash2_pack.py — the DFlash2 drafter pack from the
#                         RadixArk safetensors (--q4_0, or --convert-selector on a
#                         finished Q4_0 pack: its bf16 selector codebooks become Q4_0)
#   strata-write-profile  the uniform expert profile qwen4_family generates
#                         (tools/make_profile.py is hard-wired to 48 layers, so
#                         Qwen4's 40-layer profile comes from write_uniform_profile)
{
  lib,
  stdenvNoCC,
  makeWrapper,
  python3,
  strataSrc,
}:
let
  # Read from the code, so the package and the tools cannot disagree.
  version =
    let
      line = lib.findFirst (l: lib.hasPrefix "PRODUCT_VERSION" l) "PRODUCT_VERSION = \"0.0.0\""
        (lib.splitString "\n" (builtins.readFile "${strataSrc}/terminal/strata_cli/__init__.py"));
    in
    builtins.elemAt (lib.splitString "\"" line) 1;

  python = python3.withPackages (
    ps: with ps; [
      numpy
      regex
    ]
  );

  tools = "${strataSrc}/terminal/tools";

  ggufTools = [
    {
      name = "strata-qwen4-split";
      script = "qwen4_split_gguf.py";
    }
    {
      name = "strata-iq-pack";
      script = "iq_pack.py";
    }
    {
      name = "strata-qwen4-mtp-rt";
      script = "qwen4_mtp_rt.py";
    }
    {
      name = "strata-dflash2-pack";
      script = "dflash2_pack.py";
    }
  ];
in
stdenvNoCC.mkDerivation {
  pname = "strata-prep-tools";
  inherit version;

  src = strataSrc;
  dontUnpack = true;
  dontBuild = true;
  dontConfigure = true;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/lib

    ${lib.concatMapStringsSep "\n" (t: ''
      makeWrapper ${lib.getExe python} $out/bin/${t.name} \
        --add-flags "${tools}/${t.script}"
    '') ggufTools}

    # The profile writer is not a shipped tool; it is the deterministic uniform
    # profile `strata launch` generates for the Qwen4 packs. It needs terminal/
    # on the path to import strata_control.qwen4_family.
    cat > $out/lib/strata-write-profile.py <<'PYEOF'
    import sys

    sys.path.insert(0, "${strataSrc}/terminal")

    from strata_control.qwen4_family import write_uniform_profile

    if len(sys.argv) != 4:
        sys.exit("usage: strata-write-profile <out> <layers> <experts>")

    write_uniform_profile(sys.argv[1], int(sys.argv[2]), int(sys.argv[3]))
    PYEOF

    makeWrapper ${lib.getExe python} $out/bin/strata-write-profile \
      --add-flags "$out/lib/strata-write-profile.py"

    # The drafter's token-subset vocabularies (what `strata setup`'s
    # refresh_draft_vocab copies beside an MTP runtime): the engine reads
    # draft_vocab.bin when it is there — the English/code subset saves ~110 MiB
    # of VRAM and answers English/code 1-2% faster.
    mkdir -p $out/share/strata/data
    cp ${strataSrc}/terminal/data/draft_vocab*.bin $out/share/strata/data/

    runHook postInstall
  '';

  meta = {
    description = "Strata's model preparation tools, wrapped against the pinned source";
    homepage = "https://github.com/Niko1221/Strata";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}