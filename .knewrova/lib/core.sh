# Shared Bash routines. Only Git for Windows tools are required on Windows.
log() { printf '[Knewrova] %s\n' "$*" >&2; }
die() { log "$*"; exit 1; }
g() { "$REAL_GIT" "$@"; }
cg() { "$REAL_GIT" -C "$1" "${@:2}"; }
clean_tree() {
  local changes
  changes=$(cg "$1" status --porcelain --untracked-files=normal --ignore-submodules=none) || die "Cannot inspect worktree: $1"
  [[ -z $changes ]]
}
config() { local val; val=$(cg "$1" config --local --get "$2") || val="${3:-}"; printf '%s' "$val"; }
state_dir() { cg "$1" rev-parse --absolute-git-dir | sed 's|$|/knewrova-state|'; }

# Read only named .env values. Never source or eval a local configuration.
dotenv() {
  local root=$1 key=$2 line val
  [[ -f "$root/.knewrova/.env" ]] || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    [[ $line == "$key="* ]] || continue
    val=${line#*=}
    if [[ $val == \"*\" ]]; then val=${val:1:${#val}-2}; fi
    printf '%s' "$val"
    return 0
  done < "$root/.knewrova/.env"
}

local_path() {
  local path=$1
  if [[ $path == file:///* ]]; then
    path=${path#file://}
    [[ $path != *\?* && $path != *\#* ]] || return 1
    path=$(printf '%s' "$path" | perl -pe 's/%([0-9a-fA-F]{2})/chr(hex($1))/ge')
  fi
  if [[ $path =~ ^/[A-Za-z]:/ ]]; then path=${path:1}; fi
  path=${path//\\//}
  if [[ $path == /* || $path =~ ^[A-Za-z]:/ ]]; then
    (cd -- "$path" && pwd -P)
  else
    return 1
  fi
}

# Git hooks inherit a repository-specific environment. Commands for other
# worktrees must start without it.
clear_git_env() {
  local key
  while IFS= read -r key; do
    [[ -n $key ]] && unset "$key"
  done < <("$REAL_GIT" rev-parse --local-env-vars)
}
