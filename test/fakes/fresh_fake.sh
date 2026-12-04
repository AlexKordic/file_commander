#!/usr/bin/env bash
set -u

log_file="${FC_FRESH_FAKE_LOG:-/tmp/fc_fresh_fake.log}"

{
  printf 'cwd=%s args=' "$PWD"
  for a in "$@"; do
    printf '[%s]' "$a"
  done
  printf '\n'
} >> "$log_file"

if [[ "${1-}" == "--cmd" && "${2-}" == "session" && ( "${3-}" == "open-file" || "${3-}" == "open-location" ) ]]; then
  # A real Fresh first-open command attaches automatically if it sees a tty.
  if [[ -t 0 ]] || read -r -t 1 _input; then exit 91; fi
  exit "${FC_FRESH_FAKE_OPEN_RC:-0}"
fi

if [[ "${1-}" == "--cmd" && "${2-}" == "session" && "${3-}" == "ensure" ]]; then
  if [[ -n "${FC_FRESH_FAKE_SCENE-}" ]]; then
    printf '{"scene":"%s","pid":1}\n' "$FC_FRESH_FAKE_SCENE"
  else
    printf '{"scene":null,"pid":1}\n'
  fi
  exit 0
fi

if [[ "${1-}" == "--cmd" && "${2-}" == "session" && "${3-}" == "prepare-restart" ]]; then
  if [[ "${FC_FRESH_FAKE_RESTART_RC:-0}" == "20" && " $* " == *" --allow-legacy-checkpoint "* ]]; then exit 0; fi
  if [[ "${FC_FRESH_FAKE_RESTART_RC:-0}" != "0" ]]; then printf '%s\n' 'Restart checkpoint unavailable' >&2; fi
  if [[ "${FC_FRESH_FAKE_RESTART_RC:-0}" == "0" && " $* " == *" --force "* ]]; then printf '%s\n' '{"forced":false,"checkpoint":"confirmed"}'; fi
  exit "${FC_FRESH_FAKE_RESTART_RC:-0}"
fi

exit 0
