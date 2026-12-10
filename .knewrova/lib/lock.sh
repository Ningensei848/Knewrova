# Hold the actual OS lock for the duration of the command.
with_lock() {
  local file=$1
  shift
  # Only descendants of the current holder can reuse this exact lock.
  # The token is scoped to the lock file (not a global bypass).
  local token_file="$file.token"
  if [[ -n ${KNEWROVA_LOCK_TOKEN:-} && -f $token_file ]] &&
     [[ $(cat -- "$token_file" 2>/dev/null) == "$KNEWROVA_LOCK_TOKEN" ]]; then
    "$@"
    return
  fi
  if [[ $(uname -s) == MINGW* || $(uname -s) == MSYS* ]]; then
    # PowerShell owns the Windows file handle and launches the real command.
    local ps
    ps=$(command -v powershell.exe || command -v pwsh.exe) || die 'PowerShell is required for SMB locking.'
    local argv command status=0
    argv=$(mktemp)
    command=$(cygpath -w "$1"); shift
    printf '%s\0' "$command" "$@" > "$argv"
    KNEWROVA_LOCK_FILE="$(cygpath -w "$file")" KNEWROVA_LOCK_ARGV="$(cygpath -w "$argv")" \
      "$ps" -NoProfile -NonInteractive -File "$LIB_DIR/with-lock.ps1" || status=$?
    rm -f -- "$argv"
    return "$status"
  else
    flock -n "$file" "$BASH" -c '
      set -euo pipefail
      marker=$1; shift
      export KNEWROVA_LOCK_TOKEN=$(od -An -N16 -tx1 /dev/urandom | tr -d " \n")
      printf "%s\n" "$KNEWROVA_LOCK_TOKEN" > "$marker"
      cleanup() { rm -f -- "$marker"; }; trap cleanup EXIT
      "$@"
    ' knewrova-lock "$token_file" "$@"
  fi
}
