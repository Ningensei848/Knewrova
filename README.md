# Knewrova

閉域内の SMB 共有に置いた Git ベアリポジトリを使って、Obsidian のチーム資料を配布・更新するための構成です。

| 作業 | 使う場所 |
| --- | --- |
| 個人の日誌や下書き | チームのクローンの外にある、自分のローカル Vault |
| チームで共有する資料 | チームの作業コピーにある `Shared/` と子リポジトリ |
| 入門教材 | 親が子コミットを指定する教材リポジトリ。受講者は別フォルダに展開した練習用コピーを開く |

## 始め方

1. [導入手順](__Document/install.md)で共有クローンと個人Vaultを用意する。
2. [構成と更新手順](__Document/architecture.md)で親・子とSMBの管理範囲を確認する。
3. 更新途中で困ったら、PowerShellで `& ./.knewrova/knewrova.ps1 doctor`（Git Bashでは `bash .knewrova/knewrova doctor`）を実行する。[復旧手順](__Document/recovery.md)

管理者が Git アダプターを一度設定すると、利用者は Obsidian Git の自動コミット・自動 push または Commit-and-sync をそのまま使える。コミット前の添付退避、管轄する子の自動コミット、先行 push、上流同期を統合する。[自動同期の導入と制約](__Document/automatic-sync.md)


## 既存端末の移行（必須）

旧フックまたは旧 Git アダプターを使用している場合、Obsidianを閉じてバックアップし、更新後すぐに `& ./.knewrova/knewrova.ps1 doctor -Fix` を実行する。旧 `.script/` は撤去済みであり、移行前に同期を再開しない。初回設定・管理コマンドの詳細は [導入手順](__Document/install.md) を参照。
