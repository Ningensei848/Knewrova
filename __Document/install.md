# 導入と既存環境からの移行

## 新しく使う

管理者が共有先のACLを確認し、ベアを作る。Git for Windows と PowerShellを用意し、承認済みのKnewrovaの履歴と構成を搬入する。

```powershell
& ./.knewrova/knewrova.ps1 admin-init-bare -TopologyFile C:/approved/topology.json
```

管理者による初期投入を済ませたら、承認済みの topology と .env を参照して clone する。

```powershell
& ./.knewrova/knewrova.ps1 init -RepoRoot C:/Vault -CloneFrom R:/Knewrova.git -TopologyFile C:/approved/topology.json -EnvFile C:/approved/knewrova.env
```

教材の子も承認済み topology に登録する。既存の子も同じフックを使う場合は `& ./.knewrova/knewrova.ps1 install-hooks` を使う。ローカルの `.env` に `TEAM_REPO` を指定する。Windowsセットアップは以下の統合CLIを利用する。

個人用Vaultを作る場合は、Git Bashから新しい兄弟フォルダを作り、そちらをObsidianで開く。

```sh
bash .knewrova/knewrova init-personal "../個人 Vault"
```

## 既存の Vault を移す

1. Obsidianを閉じ、個人ノート・添付・未コミット変更を別の場所にバックアップする。
2. `MyWork/` を個人Vaultへコピーし、リンク先と添付も個人側で確認する。共有リポジトリやその履歴に個人ノートが既に入っている場合は共有管理者へ相談する。ignore は既に追跡されたファイルや過去のコミットを消さない。
3. sparse-checkout を使う既存のコピーでは、更新後に `git sparse-checkout add .knewrova` で管理コマンドを展開する。更新直後、Obsidianを再起動する前に `& ./.knewrova/knewrova.ps1 doctor -Fix` を実行する。既知の旧 hooksPath（親と初期化済みの子）および旧ランチャーの .exe.paths を新パスへ移行する。未知の独自 hooksPath は上書きせず停止する。旧UIからの自動同期はこの移行完了まで停止しておく。
4. `git config --global --show-origin --get-all protocol.file.allow` と `git config --global --show-origin --get-all safe.directory` で、過去に設けた許可を管理者と確認する。既存値を削除・変更する場合は、他のリポジトリへの影響も確認する。
5. `git status --short --untracked-files=all` で、新しい ignore によって見えるようになった既存ファイルを確認する。共有へ登録するファイルを名前で指定してステージする。

`user-map.json` は用意する場合に端末側で作る。既存パスとリンクを保つため `MyWork/`、`__Attachment/`、`__Template/` の名前は移行時も使える。写真・PDFなど大きい添付は既定10 MiBを超えるとコミットを拒否する。添付を縮小する場合は別コピーで作業し、リンクを確認する。自動添付退避を設定する場合は [自動同期](automatic-sync.md) を参照する。許容サイズを変える管理判断は `knewrova.maxAttachmentBytes` のローカル設定で行う。

## プラグインを閉域に搬入する

1. 配布担当者が確認済みのプラグイン配布ファイルを配置し、`plugins.sha256.json` に相対パスと SHA-256 を列挙する。各プラグインの `main.js` と `manifest.json` を含める。
2. マニフェスト自体の SHA-256 を、共有フォルダの書き込み権限から独立した承認経路で端末管理者へ渡す。端末では `.env` の `PLUGINS_SOURCE_DIR` と `PLUGINS_MANIFEST_SHA256` に設定する。
3. Obsidianを閉じ、プラグインを配置済みのVaultで次を実行する。最初に対象を確認し、適用時は `-DryRun` を外す。配置後のプラグイン有効化は端末側の運用に従う。

```powershell
& ./.knewrova/knewrova.ps1 obsidian -RepoRoot . -DryRun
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


## Windows 統合CLI

管理者が承認済み Git for Windows / PowerShell 5.1 を用意し、共有ドライブを組織の手順で割り当ててから実行する。アプリケーション制御を迂回する自動インストール・SMB認証情報の保存はしない。初回はローカルの .env と user-map.json を準備する（別ファイルを指定するには -EnvFile / -TopologyFile）。

```powershell
& ./.knewrova/knewrova.ps1 doctor
& ./.knewrova/knewrova.ps1 init -RepoRoot C:/Vault -CloneFrom R:/UsersVault/example.git -EnvFile C:/approved/knewrova.env -TopologyFile C:/approved/topology.json
& ./.knewrova/knewrova.ps1 install-hooks -RepoRoot C:/Vault -EnableAutomaticSync
& ./.knewrova/knewrova.ps1 sync -RepoRoot C:/Vault
```

既存のGit cloneでは -CloneFrom を省略可能。管理者が承認した topology は JSON オブジェクトで、例は次の通り。実在の端末・ユーザーの情報を公共リポジトリにコミットしない。user-map.example.json をひな型にする。

```json
{
  "submodules": [
    {"path":"Shared/Project/example","url":"R:/Submodule/Shared/Project/example.git","branch":"main","managed":true},
    {"path":"Shared/Guide","url":"R:/Submodule/Guide.git","branch":"main","managed":false}
  ],
  "sparsePaths":["Shared/Project/example","Shared/Guide"],
  "trustedDirectories":[],
  "bareRepositories":[{"path":"R:/Submodule/Guide.git","branch":"main"}]
}
```

- `submodules`: 明示された子だけ新規登録する。登録済みの子は設定と照合し、`SUBMODULE_ROOT`（承認済みのコンテナ）または topology の完全一致で許可する。既に登録された入れ子は親と同様に検査する。既存の異なるgitlinkを自動で巻き戻さない。新規追加は親のIndexに記録するので、管理者が確認後にコミットする。
- `managed: true`: 自分に更新権限がある子のみ。既存の追跡ブランチとの不一致は停止する。
- `sparsePaths`: 指定時だけ収束。個人領域を含めない。省略時は既存設定を保持する。
- `trustedDirectories`: 必要な場合だけ、ACL確認済みベアの絶対パスを明示する。ワイルドカードは禁止。
- `bareRepositories`: 管理者専用。既存ベアの履歴を上書きせず、空のベアを初期化する。任意の `seed` に承認済みソースベアを指定可能。

```powershell
& ./.knewrova/knewrova.ps1 admin-init-bare -TopologyFile C:/approved/topology.json -DryRun
& ./.knewrova/knewrova.ps1 admin-init-bare -TopologyFile C:/approved/topology.json
& ./.knewrova/knewrova.ps1 doctor -Fix
```

初期 .obsidian は別途承認済みパッケージを配置する。init は .default.json から不足設定だけ生成し、プラグインは従来どおり承認済みマニフェストの完全なハッシュを検証する。-EnableAutomaticSync は Obsidian Git が導入済みのときのみ指定する。-ManualOnly はネイティブ起動が許可されない端末用で、自動同期を無効にして承認済み Git Bash の sync を使う。


### 移行完了確認

```powershell
& ./.knewrova/knewrova.ps1 doctor
& ./.knewrova/knewrova.ps1 doctor -Fix
git config --local --get core.hooksPath
git submodule foreach --recursive 'git config --local --get core.hooksPath'
```

すべてのフックパスがレビュー済みの `.knewrova/hooks` を指すことを確認する。既存のカスタムパスは管理者が別途確認し、管理下の hooksPath を設定する。ランチャーの .exe.paths が別の配布元の旧スクリプトを参照する場合も、管理者が検証済みの新しいインストールを行う。端末の構成ファイルはGitのコミットで自動更新されないため、実端末ごとに移行が必要。
