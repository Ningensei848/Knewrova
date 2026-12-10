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

1. 子で必要なノートと添付を検査し、コミットと明示的なpushを行う。
2. 親で記録する子コミットを確認し、gitlink を明示的にステージする。
3. 親コミットを作り、PowerShellで親のルートから次を実行する。

```powershell
& ./.knewrova/push.ps1 -Remote origin
```

別の作業コピーを指定する場合は `-RepoRoot` を使う。このコマンドは現在のブランチを同名のリモートブランチに送る。子からは親にある同コマンドを `-RepoRoot` 指定で実行する。push URL は単一のローカルパスまたは file URI を設定する。Windows の宛先制限に合わせ、SMB には割り当て済みのドライブを使用する。既存のクライアント方針では、共有先のベア名（.git を除く）と端末のユーザープロファイル名が一致する場合に main の更新を許可する。

push コマンドは共有ベア内の `knewrova-push.lock` を排他オープンし、Git終了時に閉じる。空ファイルは常設で、時刻を根拠に削除しない。旧フックを使うクライアントや素の `git push` とも同じ排他を成立させるには、書き込み利用者全員を移行する必要がある。実 SMB の切断・再接続時の挙動は導入先で確認する。ベアは通常の Git の非 fast-forward 拒否を利用し、保護方針と ACL は共有側で管理する。
