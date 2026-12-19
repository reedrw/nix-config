# Strata on this host: base Qwen4-35B-A3B at ISTA-DASLab's GSQ-RCO IQ3_XXS
# with the in-file blk.40 MTP drafter, 262K context, CPU vision.
# The model files live under /var/lib/strata (outside the store). `modelFetch`
# installs a one-shot service that downloads the pinned files (each checked
# against a sha256) and prepares the trunk view, the expert-index pack, the MTP
# runtime and the expert profile there; run it once with
# `systemctl start strata-model-fetch`, then start the server with
# `systemctl start strata` (not at boot: the expert cache holds the GPU while
# it runs). The files of the previous Swift run stay in the same directory
# under their old names; they are no longer referenced and can be deleted.
{
  # Model state and logs live under /var/lib/strata, which the service sees
  # through systemd's own StateDirectory bind mount. The persist mount lives at
  # /var/lib/private/strata (the DynamicUser layout): a DynamicUser with
  # StateDirectory= migrates any public /var/lib/strata it finds into
  # /var/lib/private, and a bind mount there cannot be renamed — the service
  # died with status 238/STATE_DIRECTORY (Device or resource busy). Mounting
  # the persistence at the private path leaves the public path free for
  # systemd to manage. Note: moving this path again makes
  # copy-existing-persist-paths prune the old one from the persist subvolume
  # on the next switch — it snapshots first, but move the data by hand.
  custom.persistence.directories = [ "/var/lib/private/strata" ];

  custom.strata = {
    enable = true;
    autoStart = true;
    lazyLoad = true;
    idleUnloadSeconds = 1200;
    port = 8989;
    # Off loopback so other tailnet nodes can reach it (the laptop's pi points
    # at it over tailscale). Strata answers any key when none is set, so this
    # exposes the API to anything the firewall lets in on 8989.
    host = "0.0.0.0";
    openFirewall = true;
    modelFetch.enable = true;
    modelName = "qwen4-35b-a3b-gsq-rco-iq3_xxs";
    arch = "qwen4exp_q4_lite";
    tokenizer = "/var/lib/strata/packs/qwen4-35b-a3b-gsq-rco-iq3_xxs/tokenizer";
    args = [
      "--pack" "/var/lib/strata/packs/qwen4-35b-a3b-gsq-rco-iq3_xxs"
      "--native" "/var/lib/strata/models/qwen4-35b-a3b/trunk40-GSQ-RCO-IQ3_XXS.gguf"
      "--native-dense-gguf" "/var/lib/strata/models/qwen4-35b-a3b/trunk40-GSQ-RCO-IQ3_XXS.gguf"
      "--ple-gguf" "/var/lib/strata/models/qwen4-35b-a3b/Qwen4-35B-A3B-PLE-Q8_0.gguf"
      "--expert-profile" "/var/lib/strata/models/qwen4-35b-a3b/expert-profile-40x256-q4_k_xl.bin"
      "--expert-cache" "auto"
      "--prefill" "4096"
      "--vram-reserve-mib" "512"
      "--kv" "int8"
      "--kv-resident" "32768"
      "--max-context" "262144"
      "--mmap-experts"
      "--ple-io" "direct"
      "--resident-budget-gib" "12"
      "--mtp" "/var/lib/strata/models/qwen4-35b-a3b/mtp-rt-blk40"
      "--spec" "3"
      "--vision"
      "--ram-keep-gib" "2"
      "--prompt-cache" "2"
    ];
    drafting = "mtp";
    effort = "high";
    thinking = "on";
    gpu = 0;
    environment = {
      # HIP device 1 is the 7700X's iGPU (gfx1036), which the engine has no
      # code for; pin the dGPU. STRATA_RESIDENT_PIN as the trial's run config
      # has it.
      HIP_VISIBLE_DEVICES = "0";
      STRATA_RESIDENT_PIN = "0";
    };
    vision = {
      enable = true;
      mmproj = "/var/lib/strata/models/qwen4-35b-a3b/mmproj-base-BF16.gguf";
      model = "/var/lib/strata/models/qwen4-35b-a3b/trunk40-GSQ-RCO-IQ3_XXS.gguf";
      threads = 8;
    };
  };
}
