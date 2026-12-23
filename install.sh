#!/usr/bin/env bash

set -e

dir="$(dirname "$(readlink -f "$0")")"
flakePath="${flakePath:-"$dir"}"

# if SUDO_ASKPASS is set, use sudo -A
if [ -n "$SUDO_ASKPASS" ]; then
  sudo() {
    SUDO_ASKPASS="$SUDO_ASKPASS" command sudo -A "$@"
  }
fi

# if user is root, sudo should do nothing
if [ "$(id -u)" -eq 0 ]; then
  sudo() {
    "$@"
  }
fi

helpMessage(){
  local green='\033[0;32m'
  local yellow='\033[0;33m'
  local bold='\033[1m'
  local NC='\033[0m' # No Color
  echo -e "Usage: ${bold}$(basename "$0") ${yellow}[--boot|--switch|--build|--build-vm|--help] ${NC}[HOST]"
  echo -e "${green}  --boot         ${NC}Build and add boot entry for the system configuration"
  echo -e "${green}  --build        ${NC}Build the system configuration"
  echo -e "${green}  --help         ${NC}Show this help message"
  echo -e "${green}  --switch       ${NC}Build and switch to the system configuration (default)"
  echo -e "${green}  --verbose      ${NC}Enable verbose output"
}

getFlakeRef(){
  local ref
  local flake

  pushd "$flakePath" > /dev/null
    ref=""
    # check if repo is dirty (unstaged OR staged changes); untracked files are
    # invisible to flakes anyway, so they don't count as dirty here
    if git diff --quiet && git diff --cached --quiet; then
      ref="?ref=$(git rev-parse --abbrev-ref HEAD)"
    fi
  popd > /dev/null

  flake="git+file://${flakePath}${ref}"
  echo "$flake"
}

updateFlakePathFile(){
  local hostname
  hostname="$1"

  if [ -d "$flakePath/nixos-configurations/$hostname" ]; then
    echo -e "$flakePath" > "$flakePath/nixos-configurations/$hostname/.flake-path"
  fi
}

main(){
  nixCommand=(nix --experimental-features 'pipe-operator nix-command flakes' --accept-flake-config)
  logFormat=(--log-format bar-with-logs)
  flake="$(getFlakeRef)"

  for arg in "${@}"; do
    if [ "$arg" == "--" ]; then
      pushd "$flakePath" || true
      exec claude "/ldp $*"
    fi
  done

  case $1 in
    --boot)
      hostname="${2:-$(hostname)}"
      updateFlakePathFile "$hostname"
      sudo nixos-rebuild boot --flake "$flake#$hostname" --accept-flake-config "${logFormat[@]}" "${@:3}"
      ;;
    --build)
      if [ "$#" -lt 2 ]; then
        output="$(hostname)"
      else
        output="$2"
      fi
      case $output in
        *@*)
          "${nixCommand[@]}" build "${logFormat[@]}" "$flake#homeConfigurations.$output.activationPackage" "${@:3}"
          ;;
        pre-commit)
          system="$(nix eval --impure --raw --expr 'builtins.currentSystem')"
          "${nixCommand[@]}" build "${logFormat[@]}" "$flake#checks.${system}.pre-commit" "${@:3}"
          ;;
        nixos-vm)
          "${nixCommand[@]}" build "${logFormat[@]}" "$flake#nixosConfigurations.$output.config.system.build.vm" "${@:3}"
          ;;
        nixos-iso)
          "${nixCommand[@]}" build "${logFormat[@]}" "$flake#nixosConfigurations.$output.config.system.build.isoImage" "${@:3}"
          ;;
        *)
          "${nixCommand[@]}" build "${logFormat[@]}" "$flake#nixosConfigurations.$output.config.system.build.toplevel" "${@:3}"
          ;;
      esac
      ;;
    --help|-h)
      helpMessage
      ;;
    --list-outputs)
      nix eval --impure --raw --expr "
        let
          flake = builtins.getFlake \"$flake\";
          nixosConfigurations = builtins.attrNames flake.nixosConfigurations;
          homeConfigurations = builtins.attrNames flake.homeConfigurations;
        in
          builtins.concatStringsSep \"\\n\" (nixosConfigurations ++ homeConfigurations) + \"\\n\""
      ;;
    --list-systems)
      nix eval --impure --raw --expr "
        let
          flake = builtins.getFlake \"$flake\";
          nixosConfigurations = builtins.attrNames flake.nixosConfigurations;
        in
          builtins.concatStringsSep \"\\n\" nixosConfigurations + \"\\n\""
      ;;
    --force-shell)
      shift;
      nix develop \
        --extra-experimental-features "flakes nix-command" \
        --accept-flake-config \
        --show-trace \
        --command "$flakePath/install.sh" "$@" \
      || nix-shell --run "$flakePath/install.sh $*"
      ;;
    --verbose|-v)
      shift;
      set -x
      main "$@"
      ;;
    --switch|*)
      specialisation=""
      if test -f "/etc/nixos/specialisation"; then
        specialisation="$(cat /etc/nixos/specialisation)"
      fi
      hostname="${2:-$(hostname)}"
      updateFlakePathFile "$hostname"

      if test -z "$specialisation"; then
        sudo nixos-rebuild switch \
          --flake "$flake#$hostname" \
          --accept-flake-config "${logFormat[@]}" "${@:3}"
      else
        sudo nixos-rebuild switch \
        --flake "$flake#$hostname" \
        --specialisation "$specialisation" \
        --accept-flake-config "${logFormat[@]}" "${@:3}"
      fi

      if test -f "$ZDOTDIR/.zcompdump"; then
        rm "$ZDOTDIR/.zcompdump"
      fi
      ;;
  esac
}
main "$@"
