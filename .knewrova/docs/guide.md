# 導入・復旧ガイド

## 管理者：準備と初期化

承認済みGit for Windows（Bash/Perl同梱）、Windows PowerShell 5.1、Obsidianを用意し、組織の手順でSMBドライブを割り当てる。ベアリポジトリと画像共有先のACLを確認する。配布済み設定の変数は `.knewrova/.env.example` を `.knewrova/.env` にコピーして指定する。トポロジーも `.knewrova/user-map.example.json` を `.knewrova/user-map.json` にコピーする。どちらも端末ローカル専用。別の管理者承認済みファイルを `-EnvFile` / `-TopologyFile` で指定できる。

```powershell
& ./.knewrova/knewrova.ps1 admin-init-bare -TopologyFile C:/approved/topology.json -DryRun
& ./.knewrova/knewrova.ps1 admin-init-bare -TopologyFile C:/approved/topology.json
& ./.knewrova/knewrova.ps1 init -RepoRoot C:/Vault -CloneFrom R:/UsersVault/example.git -EnvFile C:/approved/knewrova.env -TopologyFile C:/approved/topology.json
```

既存クローンの初期化は `-CloneFrom` を省略できる。配布側で承認済みの設定を用意し、必要時に初期化する。次はトポロジーの例。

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

- `submodules`: 新規登録の明示リスト。既存・入れ子は承認済みURL（明示一致、または `SUBMODULE_ROOT` 内）に限る。新しいgitlinkはレビューしてコミットする。
- `managed: true`: 自動更新可能な子のみ指定。固定教材はfalse。既存ブランチの強制上書きなし。
- `sparsePaths`: 指定時だけ設定する。管理層と`__Attachments` / `__Templates`を含め、個人ノートは含めない。
- `trustedDirectories`: ACL確認済みベアの絶対パスだけ。ワイルドカードは禁止。
- `bareRepositories`: 空のベアを初期化し、非fast-forwardとref削除を拒否。任意の `seed` は承認済みベア。
- `TEAM_REPO` は読み取り用upstream、`UPLOAD_ROOT` は検証済み画像共有先。

個人Vaultは `bash .knewrova/sync.sh init-personal "../Personal Vault"` で独立フォルダを作る。実データは共有クローン外に置く。公開したい内容だけ共有側へコピーする。

## Obsidian 配布・同期

承認済み `.obsidian` の初期パッケージを別途用意する。添付先は `__Attachments`、コアTemplatesとTemplaterのテンプレート・ユーザースクリプト先は `__Templates` に設定する。個人Vault内の別設定は変更しない。

共有の `plugins.sha256.json` にすべての配布ファイルを記載（schema: 1、files: path/sha256の配列、各main.jsとmanifest.json必須）。マニフェスト自体のSHA-256は共有書込権限から独立した承認経路で渡し、`PLUGINS_MANIFEST_SHA256` に設定する。Obsidianを閉じて、`obsidian -DryRun` で対象確認後に `-DryRun` を外す。既存データ設定を保持し、同一版は再配置しない。

```powershell
& ./.knewrova/knewrova.ps1 obsidian -DryRun
& ./.knewrova/knewrova.ps1 install-hooks -EnableAutomaticSync
& ./.knewrova/knewrova.ps1 sync
```

表示されたexeをObsidian GitのCustom Git binary pathに初回指定（許可済みObsidian CLIを `-ObsidianCli` / `-VaultId` で指定可）。Obsidian Git 2.44.0のデスクトップコマンド方式に対応、5分コミット・20分push、独自サブモジュール同期は無効。ネイティブランチャーが禁止される端末は `-ManualOnly` で自動同期を停止し、許可済みGit Bashの `bash .knewrova/sync.sh sync` を使う。ポリシーを迂回しない。

## 異常時

`bash .knewrova/sync.sh doctor` または `& ./.knewrova/knewrova.ps1 doctor` は診断のみ。 `doctor -Fix` は管理設定を収束させるがノート・履歴を破棄しない。

- 競合・子コミット不一致・編集中：Obsidianを閉じ、未コミット変更と添付を別の場所へ保存してから解消する。
- ロックが取れない：稼働中の端末とSMB接続を確認し、終了後再試行する。空ファイルの残存は正常。時間だけで削除しない。
- ジャーナルが残る：Gitディレクトリの `knewrova-state/media-pending.json` を保持し、次回アダプターが既知の内容のみ復元する。新しい編集があれば手動確認。完了済みの `media-complete-*` にも原文を保持する。
- プラグイン中断：Obsidianを閉じ、`.obsidian/knewrova-backup-*` と現状を比較。現状を退避後に復元する。
- file transport拒否：取得元を全件確認した上で対象操作にだけ `git -c protocol.file.allow=always submodule update --init -- <path>` を使う。グローバル許可はしない。
- ベアの破損疑い：書き込み停止、バックアップ、管理者による `git fsck --full`。

本版は旧パス・旧設定との互換性を提供しない。新規導入を前提とし、既存環境の業務データは別途保全すること。既存端末を更新する場合、Obsidianを閉じてバックアップした上で、添付・テンプレートのパスとリンクを確認し、`obsidian` で設定を収束させる。旧Gitアダプターの sidecar は旧スクリプトを参照する場合があるため、`install-hooks -EnableAutomaticSync` で新しいアダプターを生成・指定してから同期を再開する。
