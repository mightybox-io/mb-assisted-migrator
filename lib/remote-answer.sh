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
  local command="${!#}" output line prefix framed answer="" status="" ssh_status=0 mangled=no status_seen=no framed_seen=no
  # Some gateways write a banner without a trailing newline before the remote
  # command starts. Separate it from our first framed line; an unmarked banner
  # remains diagnostic output and cannot become part of the answer.
  local wrapper="printf '\\n'; { ( $command ); printf '\\nmb-status=%s\\n' \"\$?\"; } | sed -u 's/^/mb-answer:/'"
  if [[ "${MB_REMOTE_SCRIPT_TRANSPORT:-}" == yes ]]; then
    output="$(ssh "${@:1:$#-1}" 'bash -s' <<< "$wrapper")" || ssh_status=$?
  else
    output="$(ssh "${@:1:$#-1}" "$wrapper")" || ssh_status=$?
  fi
  while IFS= read -r line; do
    case "$line" in
      mb-answer:mb-status=*)
        framed_seen=yes
        [[ "$status_seen" == no ]] || mangled=yes
        status="${line#mb-answer:mb-status=}"; status_seen=yes ;;
      mb-answer:*)
        framed_seen=yes
        [[ "$status_seen" == no ]] || mangled=yes
        answer+="${line#mb-answer:}"$'\n' ;;
      # A gateway may write a warning without a newline just before one of
      # our framed lines. The framed suffix is intact; keep the prefix out of
      # the answer. Two markers on one line, or output after the trailer,
      # cannot be recovered and remain a hard failure.
      *mb-answer:*)
        framed_seen=yes
        prefix="${line%%mb-answer:*}"
        framed="${line#*mb-answer:}"
        printf '%s\n' "$prefix" >&2
        if [[ "$framed" == *mb-answer:* || "$status_seen" == yes ]]; then
          mangled=yes
        elif [[ "$framed" == mb-status=* ]]; then
          status="${framed#mb-status=}"; status_seen=yes
        else
          answer+="$framed"$'\n'
        fi ;;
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
  if [[ ! "$status" =~ ^[0-9]+$ ]]; then
    if [[ "$framed_seen" == no ]]; then
      printf 'The remote command returned no framed answer\n' >&2
    elif [[ "$status_seen" == no ]]; then
      printf 'The remote answer ended before its status\n' >&2
    else
      printf 'The remote answer had an invalid status\n' >&2
    fi
    return 1
  fi
  return "$status"
}

# remote_stream_command COMMAND
# A binary answer cannot be marked, so the host holds the command's stderr and
# sends it only when the command fails.
remote_stream_command() {
  printf 'exec 3>&1; mb_errors="$( ( %s ) 2>&1 1>&3 )"; mb_status=$?; [ "$mb_status" -eq 0 ] || printf '\''%%s\\n'\'' "$mb_errors" >&2; exit "$mb_status"' "$1"
}

# Send source scripts through stdin so gateway parsers never parse the wrapper.
remote_script_answer() {
  local command="${!#}" script quoted
  [[ "$command" == 'bash -s -- '* ]] || return 2
  script="$(cat)" || return 1
  printf -v quoted '%q' "$script"
  command="bash -c $quoted -- ${command#bash -s -- }"
  MB_REMOTE_SCRIPT_TRANSPORT=yes remote_answer "${@:1:$#-1}" "$command"
}
