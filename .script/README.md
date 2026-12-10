# 管理者用のスクリプト

- [現行の導入・移行手順](../__Document/install.md)
- [現行の構成と子リポジトリの更新手順](../__Document/architecture.md)
- [診断と復旧](../__Document/recovery.md)

`__DoNotTouch` は既存端末の設定が参照するパスとして残している。初期セットアップを個別に行う場合は `Clone-and-Initialize.ps1`、`Set-HooksPath-For-Submodules.ps1`、`Setup-Obsidian.ps1` の用途を確認する。プラグイン同期は導入手順の独立した操作として行う。自動同期の正本は `knewrova-hooks/` の Bash アダプターと共通ライブラリ。旧 `hooks/` は既存端末向けの薄い入口として機能する。[自動同期](../__Document/automatic-sync.md) を参照。

サブモジュールの一括初期構築など、既存環境の背景と従来スクリプトの個別仕様は [旧版の運用メモ](https://github.com/Ningensei848/Knewrova/blob/a4cfcc4bd067eb55058946c3bf9a997da32fa569/.script/README.md) を参照できる。そこにある自動コミット、画像退避、ロックの説明は旧版の動作を記録したもの。
