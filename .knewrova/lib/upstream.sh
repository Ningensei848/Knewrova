integrate_ref() {
  local root=$1 remote=$2 branch=$3
  cg "$root" fetch --no-tags "$remote" "$branch"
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
        cg "$child" fetch --no-tags "$bare" "$expected"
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
