#!/usr/bin/env bash
# A Git executable adapter. Standard Git queries pass through untouched.
set -euo pipefail
# Native launchers may inherit only the Windows Git cmd directory on PATH.
if [[ -x /usr/bin/uname.exe ]]; then export PATH="/usr/bin:/mingw64/bin:$PATH"; fi
SELF=$(cd -- "$(dirname -- "$0")" && pwd -P)/$(basename -- "$0")
LIB_DIR="$(dirname "$SELF")/lib"
REAL_GIT=${KNEWROVA_REAL_GIT:-$(command -v git)}
export KNEWROVA_REAL_GIT="$REAL_GIT"
source "$LIB_DIR/core.sh"
source "$LIB_DIR/lock.sh"
source "$LIB_DIR/media.sh"
source "$LIB_DIR/submodule.sh"
source "$LIB_DIR/upstream.sh"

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
if ! $inside; then
  state=$(state_dir "$policy_root")
  mkdir -p -- "$state"
  with_lock "$state/pipeline.lock" "$BASH" "$SELF" --inside "${original[@]}" ||
    die 'Synchronization paused. Retry from Obsidian Git or run doctor.'
  exit
fi
shift
export KNEWROVA_PIPELINE_ACTIVE=1
KNEWROVA_RECOVER_ONLY=1 prepare_media "$root" >&2
case "$command_name" in
  commit)
    # Path-limited, amend, and interactive commits use Git's ordinary semantics.
    simple=true
    args=("$@")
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
    if [[ -n $previous ]]; then
      cg "$root" cat-file -e "$previous^{commit}" || die 'Fetch the destination before retrying.'
      commits=$(cg "$root" rev-list "$head" "^$previous")
    else
      commits=$(cg "$root" rev-list "$head")
    fi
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
