# 構成と更新

```mermaid
flowchart LR
  Team["チーム作業コピー"] -->|"明示的な push"| Share["SMB のチーム bare"]
  Team -->|"子コミットを固定"| Guide["教材の子リポジトリ"]
  Guide -->|"指定版を配布"| Practice["各自の練習用 Vault"]
  Personal["個人 Vault"] -.->|"公開するノートを選んでコピー"| Team
```

個人 Vault は共有作業コピーの外に置く。共有先のアクセス制御は SMB の ACL で管理する。sparse-checkout は見えるパスを絞る機能として使う。共有ベアリポジトリの管理者は更新の競合対策に加え、SMB 上でのバックアップ・検証・復旧を担当する。

## 親に Obsidian 教材を組み込む

教材の管理者用 Git bundle を clone して、子の main と配布タグを許可済みの内部ベアリポジトリへ登録する。親のレビュー用ブランチで、実際のマップ済みドライブのパスを指定して登録する。

```sh
git -c protocol.file.allow=always submodule add -- R:/Submodule/Guide.git modules/obsidian-guide
git -C modules/obsidian-guide checkout --detach v1.1.0
git add .gitmodules modules/obsidian-guide
git commit -m "Adopt Obsidian work guide v1.1.0"
```

タグを更新するときは子コミットを先に子リモートで利用可能にし、親の gitlink をステージしてレビューを受ける。履修者が書き込むフォルダは配布 ZIP の展開先とする。通常の親更新は固定コミットに揃える。コミットを固定した子で detached HEAD は正常であり、子を編集するときは独立した子の作業コピーを使う。

## 共有資料を更新する

[自動同期の導入と動作](automatic-sync.md) に従って Git アダプターを設定する。通常は Obsidian Git の Commit-and-sync や定期同期を使用する。

管理者がコマンドから同じ経路を実行するときは、Git Bashで次を使う。

```sh
bash .script/knewrova-hooks/knewrova-sync.sh -C . push origin main
```

共有ベアの ACL と非 fast-forward・削除拒否を管理者が設定し、書き込みを行う端末はすべてアダプターへ移行する。古い子コミットの到達性は親送信前に確認する。
