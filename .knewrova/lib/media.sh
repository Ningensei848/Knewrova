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
  (cd "$root" && perl "$LIB_DIR/media.pl" "$REAL_GIT" "$root" "$state" "$share" "$age")
}
