#!/usr/bin/env bash
# A managed SSH gateway can deliver a remote command's stderr on our stdout, so
# one harmless warning from a tool there becomes part of the answer, or corrupts
# a stream. Every remote command whose output is read goes through one of these.
# Kept out of util.sh, whose digest retained runs are bound to.

# remote_answer SSH_ARG... COMMAND
# Runs COMMAND over SSH, passing stdin through, and prints its answer. The host
# marks each answer line and ends with the exit status, so a missing or cut
# answer fails. Unmarked lines, and the answer of a failed command, go to our
# stderr so the cause stays visible.
remote_answer() {
  local command="${!#}" output line answer="" status="" ssh_status=0 mangled=no
  # Some gateways write a banner without a trailing newline before the remote
  # command starts. Separate it from our first framed line; an unmarked banner
  # remains diagnostic output and cannot become part of the answer.
  output="$(ssh "${@:1:$#-1}" "printf '\\n'; { ( $command ); printf '\\nmb-status=%s\\n' \"\$?\"; } | sed 's/^/mb-answer:/'")" || ssh_status=$?
  while IFS= read -r line; do
    case "$line" in
      mb-answer:mb-status=*) status="${line#mb-answer:mb-status=}" ;;
      mb-answer:*) answer+="${line#mb-answer:}"$'\n' ;;
      # Unmarked text ran into an answer line: the answer is not whole.
      *mb-answer:*) mangled=yes; printf '%s\n' "$line" >&2 ;;
      ?*) printf '%s\n' "$line" >&2 ;;
    esac
  done <<< "$output"
  if [[ "$mangled" == yes ]]; then
    printf 'The remote answer was mixed with unmarked gateway output\n' >&2
    status=""
  fi
  if [[ "$ssh_status" -eq 0 && "$status" == 0 ]]; then
    printf '%s' "$answer"
    return 0
  fi
  printf '%s' "$answer" >&2
  [[ "$ssh_status" -eq 0 ]] || return "$ssh_status"
  [[ "$status" =~ ^[0-9]+$ ]] || { printf 'The remote command ended without its answer\n' >&2; return 1; }
  return "$status"
}

# remote_stream_command COMMAND
# A binary answer cannot be marked, so the host holds the command's stderr and
# sends it only when the command fails.
remote_stream_command() {
  printf 'exec 3>&1; mb_errors="$( ( %s ) 2>&1 1>&3 )"; mb_status=$?; [ "$mb_status" -eq 0 ] || printf '\''%%s\\n'\'' "$mb_errors" >&2; exit "$mb_status"' "$1"
}
