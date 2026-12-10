# 導入と既存環境からの移行

## 新しく使う

管理者が共有先のACLを確認し、ベアを作る。Git for Windows と PowerShellを用意し、承認済みのKnewrovaの履歴と構成を搬入する。

```powershell
git init --bare --shared R:/Knewrova.git
git -C R:/Knewrova.git config receive.denyNonFastForwards true
git -C R:/Knewrova.git config receive.denyDeletes true
```

管理者による初期投入を済ませたらローカルへ clone する。承認済みの `.gitmodules` を確認してから対象の子を取得する。

```sh
git clone -- R:/Knewrova.git Knewrova
cd Knewrova
git -c protocol.file.allow=always submodule update --init -- modules/obsidian-guide
git config --local core.hooksPath .script/knewrova-hooks/bin
```

教材の子パスは登録済みの場合の例。既存の子も同じフックを使う場合は `.script/__DoNotTouch/Set-HooksPath-For-Submodules.ps1` を使う。ローカルの `.env` に `TEAM_REPO` を指定する。従来のWindowsセットアップは必要なものだけ [セットアップの一覧](../.script/README.md) から実行できる。

個人用Vaultを作る場合は、Git Bashから新しい兄弟フォルダを作り、そちらをObsidianで開く。

```sh
bash .knewrova/knewrova init-personal "../個人 Vault"
```

## 既存の Vault を移す

1. Obsidianを閉じ、個人ノート・添付・未コミット変更を別の場所にバックアップする。
2. `MyWork/` を個人Vaultへコピーし、リンク先と添付も個人側で確認する。共有リポジトリやその履歴に個人ノートが既に入っている場合は共有管理者へ相談する。ignore は既に追跡されたファイルや過去のコミットを消さない。
3. sparse-checkout を使う既存のコピーでは、更新後に `git sparse-checkout add .knewrova` で管理コマンドを展開する。次の作業前に `doctor` で親子の状態と `core.hooksPath` を確認する。リポジトリ外へコピーした旧フックが実行されている端末は、レビュー済みの作業コピーにあるフックへ切り替える。
4. `git config --global --show-origin --get-all protocol.file.allow` と `git config --global --show-origin --get-all safe.directory` で、過去に設けた許可を管理者と確認する。既存値を削除・変更する場合は、他のリポジトリへの影響も確認する。
5. `git status --short --untracked-files=all` で、新しい ignore によって見えるようになった既存ファイルを確認する。共有へ登録するファイルを名前で指定してステージする。

`user-map.json` は用意する場合に端末側で作る。既存パスとリンクを保つため `MyWork/`、`__Attachment/`、`__Template/` の名前は移行時も使える。写真・PDFなど大きい添付は既定10 MiBを超えるとコミットを拒否する。添付を縮小する場合は別コピーで作業し、リンクを確認する。自動添付退避を設定する場合は [自動同期](automatic-sync.md) を参照する。許容サイズを変える管理判断は `knewrova.maxAttachmentBytes` のローカル設定で行う。

## プラグインを閉域に搬入する

1. 配布担当者が確認済みのプラグイン配布ファイルを配置し、`plugins.sha256.json` に相対パスと SHA-256 を列挙する。各プラグインの `main.js` と `manifest.json` を含める。
2. マニフェスト自体の SHA-256 を、共有フォルダの書き込み権限から独立した承認経路で端末管理者へ渡す。端末では `.env` の `PLUGINS_SOURCE_DIR` と `PLUGINS_MANIFEST_SHA256` に設定する。
3. Obsidianを閉じ、プラグインを配置済みのVaultで次を実行する。最初に対象を確認し、適用時は `-DryRun` を外す。配置後のプラグイン有効化は端末側の運用に従う。

```powershell
& ./.script/__DoNotTouch/Sync-ObsidianPluginsFromShare.ps1 -RepoRoot . -DryRun
```

形式は次のとおり。角括弧の説明文字は実際の64桁の16進ハッシュに置き換える。

```json
{
  "schema": 1,
  "files": [
    {"path": "sample-plugin/main.js", "sha256": "<main.js の SHA-256>"},
    {"path": "sample-plugin/manifest.json", "sha256": "<manifest.json の SHA-256>"}
  ]
}
```

置換前のパッケージは `.obsidian/knewrova-backup-*` に保存する。端末側の `data.json` と `data.default.json` は引き継ぐ。新しいパッケージに必要な実行ファイル・補助ファイルは承認済みマニフェストに漏れなく含める。

## 自動同期を有効にする

[自動同期の導入と動作](automatic-sync.md) に従い、管理者が Git アダプターを構成する。既存の共有先・ユーザー権限は実環境に合わせる。
