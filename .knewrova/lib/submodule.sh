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
  local parent=$1 path=$2 child="$1/$2" owner remote endpoint
  [[ -e "$child/.git" ]] || return 1
  case $(config "$child" knewrova.autoChild) in
    true) return 0;;
    false) return 1;;
  esac
  owner=${USERPROFILE:-}; owner=${owner//\\//}; owner=${owner##*/}
  [[ -n $owner && ( $path == "Shared/User/$owner" || $path == "Shared/Project/$owner" ) ]] || return 1
  remote=$(cg "$child" remote get-url --push origin) || return 1
  remote=${remote//\\//}; endpoint=${remote##*/}
  [[ $endpoint == "$owner.git" ]]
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
