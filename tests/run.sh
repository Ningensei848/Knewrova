#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export GIT_AUTHOR_NAME=Tester GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Tester GIT_COMMITTER_EMAIL=test@example.invalid
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

init() { git init -q -b main "$1"; }
reject() { if "$@"; then printf 'Unexpected success: %s\n' "$*" >&2; exit 1; fi; }
hook="$root/.script/__DoNotTouch/hooks/pre-commit"
cd "$tmp"
init 'child 素材'
cd 'child 素材'
printf 'child\n' > child.md
git add child.md
git commit -qm child
cd ..
init 'shared copy'
cd 'shared copy'
git config core.hooksPath "$(dirname -- "$hook")"
git -c protocol.file.allow=always submodule add -q '../child 素材' 'Shared/子 モジュール'
git commit -qm parent
child_before=$(git -C 'Shared/子 モジュール' rev-parse HEAD)
printf 'dirty\n' >> 'Shared/子 モジュール/child.md'
git -C 'Shared/子 モジュール' add child.md
cat > '引継ぎ (受付).md' <<'MD'
[[ファイル名#見出し|エイリアス]] ![[返却札 (火).png|400]] [[覚書#^id]]
MD
printf '12345678' > '返却札 (火).png'
git add -- '引継ぎ (受付).md' '返却札 (火).png'
git config knewrova.maxAttachmentBytes 8
index=$(git write-tree)
md=$(git hash-object '引継ぎ (受付).md')
png=$(git hash-object '返却札 (火).png')
"$hook"
test "$(git write-tree)" = "$index"
test "$(git hash-object '引継ぎ (受付).md')" = "$md"
test "$(git hash-object '返却札 (火).png')" = "$png"
git commit -qm attachments
test "$(git -C 'Shared/子 モジュール' rev-parse HEAD)" = "$child_before"
test "$(git -C 'Shared/子 モジュール' diff --cached --name-only)" = child.md

printf 9 >> '返却札 (火).png'
git add -- '返却札 (火).png'
index=$(git write-tree)
reject "$hook"
test "$(git write-tree)" = "$index"
printf '1' > '返却札 (火).png'
reject "$hook" # Size comes from the index, even if the working copy is now small.
git rm -f -- '返却札 (火).png' >/dev/null
"$hook"
mkdir -p MyWork
printf private > MyWork/secret.md
git add -f MyWork/secret.md
reject "$hook"
git restore --staged MyWork/secret.md
test "$(cat MyWork/secret.md)" = private

index=$(git hash-object .git/index)
bash "$root/.knewrova/knewrova" doctor > "$tmp/doctor.txt"
grep -F 'Shared/子 モジュール' "$tmp/doctor.txt" >/dev/null
test "$(git hash-object .git/index)" = "$index"
reject bash "$root/.knewrova/knewrova" init-personal './nested'
bash "$root/.knewrova/knewrova" init-personal '../個人 Vault'
test -d '../個人 Vault/MyWork/Daily'
test ! -e '../個人 Vault/.git'
reject bash "$root/.knewrova/knewrova" init-personal '../個人 Vault'

printf '%s\n' 'Hook, staging, submodule, doctor and personal Vault checks passed.'
