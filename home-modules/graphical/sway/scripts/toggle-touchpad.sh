#!/usr/bin/env nix-shell
#! nix-shell -i bash -p swayfx jq libnotify

set -euo pipefail

# Composite receivers expose a phantom touchpad whose identifier also appears
# as a keyboard/pointer device; only keep touchpads with a unique identifier.
touchpads="$(swaymsg -t get_inputs | jq -c '
  . as $all
  | [ $all[]
      | select(.type == "touchpad")
      | . as $tp
      | select([ $all[] | select(.type != "touchpad" and .identifier == $tp.identifier) ] | length == 0)
    ]')"

mapfile -t touchpad_ids < <(jq -r '.[].identifier' <<<"$touchpads")

if (( ${#touchpad_ids[@]} == 0 )); then
  echo "No touchpad found" >&2
  exit 1
fi

enabled="$(jq 'any(.libinput.send_events == "enabled")' <<<"$touchpads")"

on(){
  local id
  for id in "${touchpad_ids[@]}"; do
    swaymsg "input \"$id\" events enabled"
  done
  [[ "$#" -lt 1 ]] && notify-send "Touchpad enabled"
}

off(){
  local id
  for id in "${touchpad_ids[@]}"; do
    swaymsg "input \"$id\" events disabled"
  done
  [[ "$#" -lt 1 ]] && notify-send "Touchpad disabled"
}

toggle(){
  if [[ "$enabled" == "false" ]]; then
    on "$@"
  else
    off "$@"
  fi
}

case "${1:-}" in
  enable)  shift; on  "$@" ;;
  disable) shift; off "$@" ;;
  *)             toggle "$@" ;;
esac
