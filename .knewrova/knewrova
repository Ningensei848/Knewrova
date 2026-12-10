#!/usr/bin/env bash
# A Git executable adapter. Standard Git queries pass through untouched.
set -euo pipefail
# Native launchers may inherit only the Windows Git cmd directory on PATH.
if [[ -x /usr/bin/uname.exe ]]; then export PATH="/usr/bin:/mingw64/bin:$PATH"; fi
SELF=$(cd -- "$(dirname -- "$0")" && pwd -P)/$(basename -- "$0")
DIR="$(dirname "$SELF")"
REAL_GIT=${KNEWROVA_REAL_GIT:-$(command -v git)}
export KNEWROVA_REAL_GIT="$REAL_GIT"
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

owns_lock() {
  local marker="$1.token"
  [[ -n ${KNEWROVA_LOCK_TOKEN:-} && -f $marker && $(cat -- "$marker" 2>/dev/null) == "$KNEWROVA_LOCK_TOKEN" ]]
}
# Hold the actual OS lock for the duration of the command.
with_lock() {
  local file=$1
  shift
  local token_file="$file.token"
  if owns_lock "$file"; then "$@"; return; fi
  if [[ $(uname -s) == MINGW* || $(uname -s) == MSYS* ]]; then
    # PowerShell owns the Windows file handle and launches the real command.
    local ps
    ps=$(command -v powershell.exe || command -v pwsh.exe) || die 'PowerShell is required for SMB locking.'
    local argv command status=0
    argv=$(mktemp)
    command=$(cygpath -w "$1"); shift
    printf '%s\0' "$command" "$@" > "$argv"
    KNEWROVA_LOCK_FILE="$(cygpath -w "$file")" KNEWROVA_LOCK_ARGV="$(cygpath -w "$argv")" \
      "$ps" -NoProfile -NonInteractive -File "$DIR/knewrova.ps1" lock-run || status=$?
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

prepare_media() {
  local root=$1 share state age
  state=$(state_dir "$root")
  share=$(config "$root" knewrova.mediaRoot)
  if [[ -z $share ]]; then share=$(dotenv "$root" UPLOAD_ROOT); fi
  if [[ -z $share ]]; then
    local parent
    parent=$(cg "$root" rev-parse --show-superproject-working-tree)
    if [[ -n $parent ]]; then
      share=$(config "$parent" knewrova.mediaRoot)
      [[ -n $share ]] || share=$(dotenv "$parent" UPLOAD_ROOT)
    fi
  fi
  share=${share//\\//}
  [[ -z $share || $share == /* || $share =~ ^[A-Za-z]:/ ]] || die "Media root must be an absolute path."
  age=$(config "$root" knewrova.mediaQuietSeconds 5)
  [[ $age =~ ^[0-9]+$ ]] || die 'Invalid media quiet interval.'
  (cd "$root" && perl "$DIR/media.pl" "$REAL_GIT" "$root" "$state" "$share" "$age")
}

# Iterate gitlinks directly from the index or a tree.
gitlinks() {
  local repo=$1 source=$2 entry
  if [[ $source == index ]]; then
    cg "$repo" ls-files --stage -z
  else
    cg "$repo" ls-tree -rz "$source"
  fi | while IFS= read -r -d '' entry; do
    if [[ $entry == 160000\ * ]]; then printf '%s\0' "$entry"; fi
  done
}
gitlinks_file() {
  local file
  file=$(mktemp)
  if ! gitlinks "$1" "$2" > "$file"; then rm -f "$file"; return 1; fi
  printf '%s' "$file"
}
managed_child() {
  [[ -e "$1/$2/.git" && $(config "$1/$2" knewrova.autoChild false) == true ]]
}
ensure_child_branch() {
  local child=$1 branch=$2 head existing
  head=$(cg "$child" rev-parse HEAD)
  if existing=$(cg "$child" symbolic-ref --quiet --short HEAD); then
    [[ $existing == "$branch" ]] || die "Child $child is on $existing (expected $branch)."
    return
  fi
  if cg "$child" show-ref --verify --quiet "refs/heads/$branch"; then
    existing=$(cg "$child" rev-parse "refs/heads/$branch")
    [[ $existing == "$head" ]] || die "Detached child and branch differ: $child"
    cg "$child" switch "$branch"
  else
    cg "$child" switch -c "$branch"
  fi
}
commit_children() {
  local parent=$1 record path child branch head file
  file=$(gitlinks_file "$parent" index) || die "Cannot inspect staged gitlinks."
  while IFS= read -r -d '' record; do
    [[ ${record%%$'\t'*} == *" 0" ]] || die "Unmerged gitlink in parent index."
    path=${record#*$'\t'}
    managed_child "$parent" "$path" || continue
    child="$parent/$path"
    branch=$(config "$child" knewrova.childBranch main)
    KNEWROVA_RECOVER_ONLY=1 prepare_media "$child"
    if ! clean_tree "$child"; then
      ensure_child_branch "$child" "$branch"
      commit_children "$child"
      cg "$child" add -A
      (cd "$child" && prepare_media "$child")
      if ! cg "$child" diff --cached --quiet; then
        cg "$child" commit -m 'Knewrova: automatic child update'
      fi
    fi
    head=$(cg "$child" rev-parse HEAD)
    if [[ $(cg "$parent" rev-parse ":$path") != "$head" ]]; then
      # A previously committed child can be recovered by staging its gitlink.
      # Refuse to rewind a gitlink after an incomplete child checkout.
      local expected
      expected=$(cg "$parent" rev-parse ":$path")
      cg "$child" merge-base --is-ancestor "$expected" "$head" || die "Child does not descend from the recorded commit: $path"
      ensure_child_branch "$child" "$branch"
      cg "$parent" add -- "$path"
    fi
  done < "$file"
  rm -f -- "$file"
}
remote_contains() {
  local bare=$1 sha=$2 refs
  refs=$(cg "$bare" for-each-ref --contains="$sha" --format='%(refname)' refs/heads refs/tags 2>/dev/null) || return 1
  [[ -n $refs ]]
}
remote_path_for_child() {
  local repo=$1 tree=$2 path=$3 key childpath url
  while IFS= read -r -d '' key; do
    childpath=${key#*$'\n'}; key=${key%%$'\n'*}
    if [[ $childpath == "$path" ]]; then
      url=$(cg "$repo" config --blob "$tree:.gitmodules" --get "${key%.path}.url") || return 1
      local_path "$url"
      return
    fi
  done < <(cg "$repo" config --null --blob "$tree:.gitmodules" --get-regexp '^submodule\..*\.path$')
  return 1
}
# Verify committed links against the actual local bare remote, not cached
# remote-tracking branches. Nested links are verified from their commit trees.
publish_children() {
  local repo=$1 tree=$2 checkout=$3 rec path kind sha bare child branch head file
  file=$(gitlinks_file "$repo" "$tree") || die "Cannot inspect committed gitlinks: $tree"
  while IFS= read -r -d '' rec; do
    path=${rec#*$'\t'}; read -r _ kind sha <<< "${rec%%$'\t'*}"
    bare=$(remote_path_for_child "$repo" "$tree" "$path") || die "Child remote unavailable: $path"
    [[ $(cg "$bare" rev-parse --is-bare-repository) == true ]] || die "Child remote is not bare: $path"
    child=
    if [[ -n $checkout && -e "$checkout/$path/.git" ]]; then child="$checkout/$path"; fi
    if ! remote_contains "$bare" "$sha"; then
      [[ -n $child ]] && managed_child "$checkout" "$path" || die "Required child commit is not published: $path ($sha)"
      branch=$(config "$child" knewrova.childBranch main)
      head=$(cg "$child" rev-parse "refs/heads/$branch") || die "Missing child branch: $path"
      cg "$child" merge-base --is-ancestor "$sha" "$head" || die "Child branch does not contain $sha: $path"
      [[ $(local_path "$(cg "$child" remote get-url --push origin)") == "$bare" ]] || die "Child push URL differs from committed .gitmodules: $path"
      KNEWROVA_VERIFY_TREE="$head" prepare_media "$child"
      publish_children "$child" "$head" "$child"
      locked_push "$child" "$bare" "refs/heads/$branch:refs/heads/$branch"
      remote_contains "$bare" "$sha" || die "Child push did not publish $sha: $path"
    fi
    # Even if a child is already published, inspect its recorded nested gitlinks.
    publish_children "$bare" "$sha" "$child"
  done < "$file"
  rm -f -- "$file"
}

integrate_ref() {
  local root=$1 remote=$2 branch=$3
  cg "$root" fetch --no-tags --no-recurse-submodules "$remote" "$branch"
  if ! cg "$root" -c merge.autostash=false merge --no-edit FETCH_HEAD; then
    if cg "$root" rev-parse --verify -q MERGE_HEAD >/dev/null; then
      cg "$root" merge --abort || die 'Merge conflict requires manual recovery.'
    fi
    die "Integration of $remote/$branch stopped; local changes have been retained."
  fi
  follow_children "$root"
}
sync_destination() {
  local root=$1 remote=$2 branch=$3 bare=$4
  cg "$bare" show-ref --verify --quiet "refs/heads/$branch" || return 0
  if ! clean_tree "$root"; then log 'Destination integration deferred because work is still being edited.'; return 0; fi
  integrate_ref "$root" "$remote" "$branch"
}
sync_upstream() {
  local root=$1 branch
  cg "$root" remote get-url upstream >/dev/null 2>&1 || return 0
  if ! clean_tree "$root"; then log 'Upstream integration deferred because work is still being edited.'; return 0; fi
  local upstream
  upstream=$(cg "$root" remote get-url upstream)
  local_path "$upstream" >/dev/null || die "Upstream is not a local shared path."
  branch=$(config "$root" knewrova.upstreamBranch main)
  integrate_ref "$root" upstream "$branch"
}
follow_children() {
  local root=$1 rec path child expected file
  file=$(gitlinks_file "$root" HEAD) || die "Cannot inspect child gitlinks."
  cg "$root" diff --quiet HEAD -- .gitmodules || die "Review local .gitmodules changes before following children."
  while IFS= read -r -d '' rec; do
    path=${rec#*$'\t'}
    read -r _ _ expected <<< "${rec%%$'\t'*}"
    child="$root/$path"
    if [[ -e "$child/.git" ]]; then
      if [[ $(cg "$child" rev-parse HEAD) == "$expected" ]]; then follow_children "$child"; continue; fi
      if ! clean_tree "$child"; then log "Child has local edits; update deferred: $path"; continue; fi
      if cg "$child" symbolic-ref --quiet HEAD >/dev/null; then
        # Never detach or reset an attached branch.
        local bare
        bare=$(remote_path_for_child "$root" HEAD "$path") || die "Cannot resolve child remote: $path"
        remote_contains "$bare" "$expected" || die "Child commit is unavailable: $path"
        cg "$child" fetch --no-tags --no-recurse-submodules "$bare" "$expected"
        if ! cg "$child" merge-base --is-ancestor HEAD "$expected" 2>/dev/null; then
          log "Child branch needs review: $path"; continue
        fi
        cg "$child" merge --ff-only "$expected" || return 1
        follow_children "$child"
        continue
      fi
    fi
    # Respect sparse checkout: missing children outside the checkout scope stay missing.
    if [[ ! -e "$child/.git" && $(cg "$root" ls-files -v -- "$path") == S\ * ]]; then continue; fi
    remote_path_for_child "$root" HEAD "$path" >/dev/null || die "Cannot resolve reviewed local child URL: $path"
    cg "$root" -c protocol.file.allow=always submodule update --init --checkout -- "$path"
    follow_children "$child"
  done < "$file"
  rm -f -- "$file"
}

# List the exact outgoing commit set; missing remote object means full history.
outgoing_commits() {
  local repo=$1 tip=$2 previous=$3
  if [[ -n $previous && ! $previous =~ ^0+$ ]] && cg "$repo" cat-file -e "$previous^{commit}" 2>/dev/null; then
    cg "$repo" rev-list "$tip" "^$previous"
  else
    cg "$repo" rev-list "$tip"
  fi
}
# Hooks validate after Git has selected its index or refs.
hook_pre_commit() {
  limit=$(g config --default 10485760 --get knewrova.maxAttachmentBytes)
  [[ $limit =~ ^[1-9][0-9]{0,14}$ ]] || exit 1
  g diff --cached --no-renames --name-only --diff-filter=ACMT -z -- |
    while IFS= read -r -d '' path; do
      if [[ ${path,,} == mywork/* ]]; then
        printf '[Knewrova] Private notes must be outside the shared clone: %q\n' "$path" >&2
        exit 1
      fi
      case ${path,,} in
        *.png|*.jpg|*.jpeg|*.gif|*.bmp|*.tif|*.tiff|*.webp|*.svg|*.avif|*.heic|*.heif|*.pdf)
          type=$(g cat-file -t ":$path")
          if [[ $type == blob ]]; then
            size=$(g cat-file -s ":$path")
            if (( size > limit )); then
              printf '[Knewrova] Attachment exceeds %s bytes: %q (%s bytes). Retry after the edit is stable.\n' "$limit" "$path" "$size" >&2
              exit 1
            fi
          fi
          ;;
      esac
    done
}
guard_private_tree() {
  local repo=$1 commit=$2 entry path object
  cg "$repo" ls-tree -rz "$commit" |
    while IFS= read -r -d '' entry; do
      path=${entry#*$'\t'}
      [[ ${path,,} == mywork/* || ${path,,} == mywork ]] || continue
      object=${entry%%$'\t'*}; object=${object##* }
      case "$path:$object" in
        # Exact public placeholder blobs in immutable history.
        MyWork/README.md:93e9c58f9497555697d70c29a6ea110549016e40|MyWork/Daily/README.md:ba6d084efd01beca6bdd5e518f35dd0fdc989be4|MyWork/Misc/README.md:bffb54fb9f116996c3e532d3711eef13347c3db7) ;;
        MyWork/Daily/.gitkeep:*|MyWork/Misc/.gitkeep:*)
          [[ $entry == '100644 blob '* && $(cg "$repo" cat-file -s "$object") == 0 ]] || die 'Private data in placeholder.';;
        *) die "Private MyWork history cannot be pushed ($commit): $path";;
      esac
    done
}
hook_pre_push() {
  local repo super policy_root managed=false restricted=false destination approved=false value
  local local_ref local_sha remote_ref remote_sha extra tip commits commit
  repo=$(g rev-parse --show-toplevel)
  super=$(g rev-parse --show-superproject-working-tree)
  policy_root=${super:-$repo}
  clear_git_env
  [[ $(config "$policy_root" knewrova.pipeline false) != true ]] || managed=true
  if $managed || [[ -n $(config "$repo" knewrova.allowedRemote) || -n $(dotenv "$policy_root" TEAM_REPO) ]]; then
    restricted=true
    destination=$(local_path "$2") || die 'Unapproved or unavailable push destination.'
    while IFS= read -r value; do
      [[ -n $value ]] || continue
      [[ $(local_path "$value" 2>/dev/null || true) == "$destination" ]] && approved=true
    done < <(cg "$repo" config --local --get-all knewrova.allowedRemote || true)
    $approved || die 'Push destination is not in the approved allowlist.'
    if $managed; then
      [[ ${KNEWROVA_PIPELINE_ACTIVE:-} == 1 &&
         $(local_path "${KNEWROVA_LOCKED_REMOTE:-}" 2>/dev/null || true) == "$destination" ]] &&
        owns_lock "$destination/knewrova-push.lock" || die 'Use the Knewrova adapter with a destination lock.'
    fi
  fi
  while read -r local_ref local_sha remote_ref remote_sha extra; do
    [[ -z $extra && $local_sha =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && $remote_sha =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ && $remote_ref == refs/* ]] || die 'Malformed push update.'
    if $restricted; then
      [[ ! $local_sha =~ ^0+$ ]] || die 'Deleting shared refs is not allowed.'
      if [[ $remote_ref == refs/heads/main ]]; then
        [[ $(config "$repo" knewrova.allowMain false) == true ]] || die 'Main is not approved.'
      fi
    fi
    [[ ! $local_sha =~ ^0+$ ]] || continue
    tip=$(cg "$repo" rev-parse --verify "$local_sha^{commit}") || die 'Cannot verify non-commit push.'
    commits=$(outgoing_commits "$repo" "$tip" "$remote_sha") || die 'Cannot inspect outgoing history.'
    while IFS= read -r commit; do
      [[ -n $commit ]] || continue
      guard_private_tree "$repo" "$commit"
      # Adapter has already published children. Verify only; never mutate refs.
      if $managed; then publish_children "$repo" "$commit" ""; fi
    done <<< "$tip"$'\n'"$commits"
  done
}
hook_post_merge() {
  [[ ${KNEWROVA_PIPELINE_ACTIVE:-} != 1 ]] || return 0
  root=$(g rev-parse --show-toplevel)
  [[ $(config "$root" knewrova.pipeline false) == true ]] || return 0
  clear_git_env
  follow_children "$root"
}
case ${1:-} in
  hook-pre-commit) shift; hook_pre_commit "$@"; exit;;
  hook-pre-push) shift; hook_pre_push "$@"; exit;;
  hook-post-merge) shift; hook_post_merge "$@"; exit;;
esac

# CLI commands are separate from the Git adapter's ordinary argument contract.
case ${1:-} in
  doctor|status)
    if [[ ${2:-} == --fix ]]; then
      ps=$(command -v powershell.exe || command -v pwsh.exe) || die 'Windows configuration requires approved PowerShell. See .knewrova/docs/guide.md.'
      target=$(g -C "${3:-.}" rev-parse --show-toplevel)
      exec "$ps" -NoProfile -NonInteractive -File "$(dirname "$SELF")/knewrova.ps1" doctor -Fix -RepoRoot "$target"
    fi
    export GIT_OPTIONAL_LOCKS=0
    root=$(git -C "${2:-.}" rev-parse --show-toplevel)
    cd "$root"
    g --version
    command -v perl >/dev/null || log "Perl unavailable: image processing cannot run."
    git status --short --branch
    if ! git symbolic-ref -q HEAD >/dev/null; then printf '%s\n' 'Parent HEAD is detached.'; fi
    if [[ -n $(git ls-files -u) ]]; then printf '%s\n' 'Unresolved index entries are present.'; fi
    for marker in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do
      if [[ -e $(git rev-parse --git-path "$marker") ]]; then printf 'In progress: %s\n' "$marker"; fi
    done
    printf 'sparse-checkout: %s\n' "$(git config --default false --get core.sparseCheckout)"
    if [[ $(git config --default false --get core.sparseCheckout) == true ]]; then git sparse-checkout list; fi
    printf 'hooksPath: %s\n' "$(git config --default '(default)' --get core.hooksPath)"
    git submodule status --recursive
    git submodule foreach --recursive '
      if ! git symbolic-ref -q HEAD >/dev/null; then printf "%s: detached HEAD\n" "$displaypath"; fi
      git status --short
    '
    exit;;
  init-personal)
    if [[ $# != 2 || -e $2 || -L $2 ]]; then
      printf '%s\n' 'Supply a new folder outside the shared clone.' >&2
      exit 1
    fi
    parent=$(cd -- "$(dirname -- "$2")" && pwd -P)
    if git -C "$parent" rev-parse --git-dir >/dev/null 2>&1; then
      printf '%s\n' 'Personal Vault must be outside existing Git repositories.' >&2
      exit 1
    fi
    ancestor=$parent
    while :; do
      if [[ -e "$ancestor/.git" || -L "$ancestor/.git" || -d "$ancestor/.obsidian" ]]; then
        printf '%s\n' 'Personal Vault must be outside existing Git repositories and Obsidian Vaults.' >&2
        exit 1
      fi
      next=$(dirname -- "$ancestor")
      if [[ $next == "$ancestor" ]]; then break; fi
      ancestor=$next
    done
    target="$parent/$(basename -- "$2")"
    mkdir -- "$target"
    mkdir -p -- "$target/MyWork/Daily" "$target/MyWork/Misc"
    printf 'Personal Vault: %s\n' "$target"
    exit;;
  sync)
    shift
    repo=$(g -C "${1:-.}" rev-parse --show-toplevel)
    [[ $(config "$repo" knewrova.pipeline false) == true ]] || die 'Run install-hooks/init before managed sync.'
    state=$(state_dir "$repo")
    mkdir -p -- "$state"
    with_lock "$state/pipeline.lock" "$BASH" "$SELF" --sync-inner "$repo"
    exit;;
  --sync-inner)
    repo=$2
    state=$(state_dir "$repo")
    owns_lock "$state/pipeline.lock" || die "Sync has no pipeline lock."
    cg "$repo" add -A
    if ! cg "$repo" diff --cached --quiet || ! clean_tree "$repo"; then
      "$BASH" "$SELF" -C "$repo" commit -m 'Knewrova: automatic update' ||
        { cg "$repo" diff --cached --quiet && clean_tree "$repo"; } || die 'Commit failed.'
    fi
    "$BASH" "$SELF" -C "$repo" push
    exit;;
esac

locked_push() {
  local repo=$1 bare=$2 ref=$3 remote=${4:-origin}
  shift $(($# >= 4 ? 4 : 3))
  # Resolve and lock the exact destination; the hook verifies the destination
  # passed by Git against the held lock again.
  KNEWROVA_LOCKED_REMOTE="$bare" with_lock "$bare/knewrova-push.lock" "$REAL_GIT" -C "$repo" \
    -c push.followTags=false push --recurse-submodules=no "$@" -- "$remote" "$ref" ||
    die "Push failed or share is busy: $bare"
}
if [[ ${1:-} == --follow ]]; then
  clear_git_env
  follow_children "$2"
  exit
fi
inside=false
if [[ ${1:-} == --inside ]]; then inside=true; shift; fi
original=("$@")
global=()
while (($#)); do
  case $1 in
    -c|-C|--git-dir|--work-tree|--namespace|--config-env) (($# >= 2)) || exec "$REAL_GIT" "${original[@]}"; global+=("$1" "$2"); shift 2;;
    --git-dir=*|--work-tree=*|--no-optional-locks|--literal-pathspecs|--no-pager|--paginate|--config-env=*) global+=("$1"); shift;;
    *) break;;
  esac
done
command_name=${1:-}
case "$command_name" in commit|push|pull|merge) ;; *) exec "$REAL_GIT" "${original[@]}";; esac
root=$(g "${global[@]}" rev-parse --show-toplevel 2>/dev/null) || exec "$REAL_GIT" "${original[@]}"
super=$(cg "$root" rev-parse --show-superproject-working-tree)
policy_root=${super:-$root}
if [[ $(config "$policy_root" knewrova.pipeline false) != true ]]; then exec "$REAL_GIT" "${original[@]}"; fi
state=$(state_dir "$policy_root")
if ! $inside; then
  mkdir -p -- "$state"
  with_lock "$state/pipeline.lock" "$BASH" "$SELF" --inside "${original[@]}" ||
    die 'Synchronization paused. Retry from Obsidian Git or run doctor.'
  exit
fi
owns_lock "$state/pipeline.lock" || die "Managed command has no pipeline lock."
shift
export KNEWROVA_PIPELINE_ACTIVE=1
KNEWROVA_RECOVER_ONLY=1 prepare_media "$root" >&2
case "$command_name" in
  commit)
    # Path-limited, amend, and interactive commits use Git's ordinary semantics.
    simple=true
    while (($#)); do
      case "$1" in
        -m|-qm|--message|-F|--file) (($# >= 2)) || die 'Missing commit argument.'; shift 2;;
        --message=*|--file=*|-q|--quiet|--allow-empty) shift;;
        *) simple=false; break;;
      esac
    done
    if $simple; then
      if [[ -z $super ]]; then commit_children "$root" >&2; fi
      prepare_media "$root" >&2
    fi
    exec "$REAL_GIT" "${original[@]}"
    ;;
  push)
    flags=()
    remote=
    ref=
    while (($#)); do
      case "$1" in
        --porcelain|-q|--quiet|--progress|-u|--set-upstream) flags+=("$1");;
        --) shift; continue;;
        -*) die "Unsupported managed push option: $1";;
        *) if [[ -z $remote ]]; then remote=$1; elif [[ -z $ref ]]; then ref=$1; else die 'Managed push supports one branch.'; fi;;
      esac
      shift
    done
    branch=$(cg "$root" symbolic-ref --quiet --short HEAD) || die 'Cannot push a detached HEAD.'
    if [[ -z $remote ]]; then
      remote=$(config "$root" "branch.$branch.pushRemote")
      [[ -n $remote ]] || remote=$(config "$root" remote.pushDefault)
      [[ -n $remote ]] || remote=$(config "$root" "branch.$branch.remote" origin)
      merge_ref=$(config "$root" "branch.$branch.merge" "refs/heads/$branch")
      [[ $merge_ref == "refs/heads/$branch" ]] || die 'Configure a same-name upstream branch.'
    fi
    if [[ -n $ref && $ref != "$branch" && $ref != "refs/heads/$branch" && $ref != "refs/heads/$branch:refs/heads/$branch" ]]; then
      die 'Managed push must update the current branch to the same branch.'
    fi
    [[ -z $(config "$root" "remote.$remote.push") ]] || die 'Custom push refspecs require administrator review.'
    mapfile -t urls < <(cg "$root" remote get-url --push --all "$remote")
    if (("${#urls[@]}" != 1)); then die 'Expected exactly one configured push destination.'; fi
    bare=$(local_path "${urls[0]}") || die 'Shared bare repository unavailable.'
    [[ $(cg "$bare" rev-parse --is-bare-repository) == true ]] || die 'Push destination must be a bare repository.'
    if [[ -z $super ]]; then
      if cg "$root" diff --cached --quiet; then
        commit_children "$root" >&2
        if ! cg "$root" diff --cached --quiet; then
          cg "$root" commit -m 'Knewrova: record synchronized children' >&2
        fi
      fi
      sync_destination "$root" "$remote" "$branch" "$bare" >&2
      [[ $remote == upstream ]] || sync_upstream "$root" >&2
    fi
    head=$(cg "$root" rev-parse HEAD)
    # Verify every gitlink in each newly transferred parent commit. The bare
    # destination's current tip is a stable exclusion for this computation.
    previous=$(cg "$bare" rev-parse --verify -q "refs/heads/$branch" || true)
    if [[ -n $previous ]]; then cg "$root" cat-file -e "$previous^{commit}" || die 'Fetch the destination before retrying.'; fi
    commits=$(outgoing_commits "$root" "$head" "$previous")
    # Always verify the intended tip, including when it has already been pushed.
    if [[ $head != "$previous" ]]; then KNEWROVA_VERIFY_TREE="$head" prepare_media "$root" >&2; fi
    publish_children "$root" "$head" "$root" >&2
    while IFS= read -r commit; do
      [[ -z $commit || $commit == "$head" ]] && continue
      KNEWROVA_VERIFY_TREE="$commit" prepare_media "$root" >&2
      publish_children "$root" "$commit" "$root" >&2
    done <<< "$commits"
    locked_push "$root" "$bare" "$head:refs/heads/$branch" "$remote" "${flags[@]}"
    ;;
  pull|merge)
    # Obsidian Git 2.44 calls fetch+merge itself. A clean merge conflict is
    # aborted and reported via stderr so Git's usual UI can surface the error.
    was_clean=false
    clean_tree "$root" && was_clean=true
    if g "${original[@]}"; then follow_children "$root" >&2; exit 0; fi
    if $was_clean && cg "$root" rev-parse --verify -q MERGE_HEAD >/dev/null; then
      cg "$root" merge --abort || die 'Merge abort requires manual recovery.'
    fi
    die 'Merge or pull stopped.'
    ;;
esac
