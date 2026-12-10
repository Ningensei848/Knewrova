# Hold the actual OS lock for the duration of the command.
with_lock() {
  local file=$1
  shift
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
    flock -n "$file" "$@"
  fi
}
