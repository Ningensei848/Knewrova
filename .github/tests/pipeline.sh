#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
adapter="$root/.knewrova/knewrova"
hooks="$root/.knewrova/hooks"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export KNEWROVA_REAL_GIT=$(command -v git)

reject() { if "$@"; then printf 'Unexpected success: %s\n' "$*" >&2; exit 1; fi; }
init() { git init -q -b main "$1"; }
g() { git -C "$repo" "$@"; }
kg() { bash "$adapter" -C "$repo" "$@"; }
bare="$tmp/parent.git"
git init -q --bare -b main "$bare"
repo="$tmp/parent vault"
init "$repo"
g remote add origin "$bare"
g config core.hooksPath "$hooks"
g config knewrova.allowedRemote "$bare"
g config knewrova.allowMain true
g config knewrova.pipeline true
g config knewrova.mediaRoot "$tmp/media"
g config knewrova.mediaQuietSeconds 0
g config knewrova.maxAttachmentBytes 10
printf 'initial\n' > "$repo/topic.md"
g add topic.md
kg commit -qm initial
kg push -u origin main
mkdir -p "$repo/Attachments"
image='Attachments/会議資料 (最終).png'
printf '0123456789abcdefghijklmnopqrstuvwxyz' > "$repo/$image"
printf '![[会議資料 (最終).png|400]]\n[[ファイル#見出し|別名]]\n' > "$repo/会議.md"
g add -- "$image" '会議.md'
index=$(g write-tree)
reject kg commit -qm no-media-share
test "$(g write-tree)" = "$index"
grep -F '![[会議資料 (最終).png|400]]' "$repo/会議.md"
mkdir "$tmp/media"
sha=$(sha256sum "$repo/$image" | cut -d' ' -f1)
printf 'corrupt object' > "$tmp/media/$sha.png"
reject kg commit -qm corrupt-media
test "$(g write-tree)" = "$index"
grep -F '![[会議資料 (最終).png|400]]' "$repo/会議.md"
rm "$tmp/media/$sha.png"
# Recreate an interrupted staging transaction from its actual journal.
state=$(g rev-parse --absolute-git-dir)/knewrova-state
perl "$root/.knewrova/lib/media.pl" "$KNEWROVA_REAL_GIT" "$repo" "$state" "$tmp/media" 0
journal=$(find "$state" -name 'media-complete-*' | head -1)
cp "$journal" "$state/media-pending.json"
cp "$repo/会議.md" "$tmp/rewritten.md"
printf 'new Obsidian edit\n' >> "$repo/会議.md"
reject env KNEWROVA_RECOVER_ONLY=1 perl "$root/.knewrova/lib/media.pl" "$KNEWROVA_REAL_GIT" "$repo" "$state" "$tmp/media" 0
grep -F 'new Obsidian edit' "$repo/会議.md"
test -f "$state/media-pending.json"
cp "$tmp/rewritten.md" "$repo/会議.md"
KNEWROVA_RECOVER_ONLY=1 perl "$root/.knewrova/lib/media.pl" "$KNEWROVA_REAL_GIT" "$repo" "$state" "$tmp/media" 0
test "$(g write-tree)" = "$index"
grep -F '![[会議資料 (最終).png|400]]' "$repo/会議.md"
test ! -e "$state/media-pending.json"
kg commit -qm media
sha=$(sha256sum "$repo/$image" | cut -d' ' -f1)
test "$(sha256sum "$tmp/media/$sha.png" | cut -d' ' -f1)" = "$sha"
grep -F "会議資料 (最終).png|400](<file:///" "$repo/会議.md"
grep -F '[[ファイル#見出し|別名]]' "$repo/会議.md"
test -f "$repo/$image"
reject g ls-files --error-unmatch "$image"
test -z "$(g status --porcelain)"
# A staged note with later worktree edits must not be rewritten.
printf '![[会議資料 (最終).png|400]]\n' > "$repo/編集中.md"
g add '編集中.md'
printf '編集中\n' >> "$repo/編集中.md"
kg commit -qm active-edit
grep -F '編集中' "$repo/編集中.md"
grep -F '![[会議資料 (最終).png|400]]' "$repo/編集中.md"
g add '編集中.md'
kg commit -qm finished-edit
grep -F 'file:///' "$repo/編集中.md"
# Parent can never publish a child commit not reachable from its shared bare.
childbare="$tmp/child.git"
git init -q --bare -b main "$childbare"
init "$tmp/child source"
git -C "$tmp/child source" remote add origin "$childbare"
git -C "$tmp/child source" commit --allow-empty -qm child
git -C "$tmp/child source" push -q origin main
g -c protocol.file.allow=always submodule add "$childbare" 'Shared/子'
child="$repo/Shared/子"
git -C "$child" config core.hooksPath "$hooks"
git -C "$child" config knewrova.autoChild true
git -C "$child" config knewrova.allowedRemote "$childbare"
git -C "$child" config knewrova.allowMain true
kg commit -qm add-child
kg push
original_parent=$(git -C "$bare" rev-parse HEAD)
git -C "$child" checkout --detach -q
printf 'child work\n' > "$child/note.md"
kg commit -qm child-work
test "$(git -C "$child" symbolic-ref --short HEAD)" = main
mv "$childbare" "$childbare.offline"
reject kg push
test "$(git -C "$bare" rev-parse HEAD)" = "$original_parent"
mv "$childbare.offline" "$childbare"
kg push
test "$(git -C "$childbare" rev-parse HEAD)" = "$(git -C "$child" rev-parse HEAD)"
test "$(git -C "$bare" rev-parse HEAD)" = "$(g rev-parse HEAD)"
# A stale file isn't a held OS lock. A currently held lock blocks even if old.
mkdir -p "$bare/locks/legacy"
touch -t 200001010000 "$bare/locks/legacy" "$bare/knewrova-push.lock"
kg push
if [[ $(uname -s) != MINGW* && $(uname -s) != MSYS* ]]; then
  (
    flock -n 9
    touch -t 200001010000 "$bare/knewrova-push.lock"
    reject kg push
  ) 9>"$bare/knewrova-push.lock"
fi
kg push
# Another client can advance origin and a clean adapter push integrates it.
git clone -q "$bare" "$tmp/other work"
printf 'other team work\n' > "$tmp/other work/other.md"
git -C "$tmp/other work" add other.md
git -C "$tmp/other work" commit -qm other
git -C "$tmp/other work" push -q origin main
kg push
test "$(cat "$repo/other.md")" = 'other team work'
# A remote parent can adopt a newer child. Clean child branches fast-forward
# without detaching when the adapter merges that parent snapshot.
git -C "$tmp/child source" pull -q --ff-only origin main
printf 'child from another client\n' > "$tmp/child source/another.md"
git -C "$tmp/child source" add another.md
git -C "$tmp/child source" commit -qm 'advance child'
git -C "$tmp/child source" push -q origin main
git -C "$tmp/other work" -c protocol.file.allow=always submodule update --init -q
git -C "$tmp/other work/Shared/子" fetch -q origin
git -C "$tmp/other work/Shared/子" checkout --detach -q origin/main
git -C "$tmp/other work" add -- 'Shared/子'
git -C "$tmp/other work" commit -qm 'adopt child'
git -C "$tmp/other work" push -q origin main
kg push
test "$(git -C "$child" symbolic-ref --short HEAD)" = main
test "$(cat "$child/another.md")" = 'child from another client'

# An upstream merge conflict aborts without touching the clean local snapshot.
upstream="$tmp/upstream.git"
git clone --bare -q "$bare" "$upstream"
git clone -q "$upstream" "$tmp/upstream work"
git -C "$tmp/upstream work" config core.hooksPath ""
printf 'upstream edit\n' > "$tmp/upstream work/topic.md"
git -C "$tmp/upstream work" add topic.md
git -C "$tmp/upstream work" commit -qm upstream
git -C "$tmp/upstream work" push -q origin main
g remote add upstream "$upstream"
printf 'local edit\n' > "$repo/topic.md"
g add topic.md
kg commit -qm independent
before=$(g rev-parse HEAD)
reject kg push
test "$(g rev-parse HEAD)" = "$before"
test "$(cat "$repo/topic.md")" = 'local edit'
test -z "$(g status --porcelain)"
test ! -e "$repo/.git/MERGE_HEAD"
echo 'Automatic pipeline scenarios passed.'
# Canonical sync holds the pipeline lock across both commands, reentering it.
g remote remove upstream
printf 'one click\n' > "$repo/one-click.md"
bash "$adapter" sync "$repo"
test "$(git -C "$bare" rev-parse HEAD)" = "$(g rev-parse HEAD)"
# Ordinary Git mode still has the MyWork guard for every remote name.
public="$tmp/public.git"
git init -q --bare -b main "$public"
init "$tmp/public-client"
git -C "$tmp/public-client" config core.hooksPath "$hooks"
git -C "$tmp/public-client" remote add origin "$public"
git -C "$tmp/public-client" commit --allow-empty -qm safe
git -C "$tmp/public-client" push -q origin main
mkdir "$tmp/public-client/MyWork"
printf private > "$tmp/public-client/MyWork/private.md"
git -C "$tmp/public-client" add -f MyWork/private.md
git -C "$tmp/public-client" -c core.hooksPath=/dev/null commit -qm private
git -C "$tmp/public-client" rm -q MyWork/private.md
git -C "$tmp/public-client" commit -qm delete-private
reject git -C "$tmp/public-client" push origin main
reject git -C "$tmp/public-client" push origin HEAD:refs/heads/new-branch
echo 'Reentrant sync and private history checks passed.'
