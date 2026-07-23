# ストレージ・メモリ実表示（Storage & Memory True Meter）

macOS のメニューバーに、**ディスクとメモリの実測値**を表示する常駐アプリ。

```
SSD    RAM
73%    59%
```

## なぜ作ったか

macOS の `URLResourceKey.volumeAvailableCapacityForImportantUsageKey` は、
**実際の空き容量ではなく「空き容量＋パージ可能領域」**を返す。
Apple はこれを「重要なデータを保存する余地があるかを判断するための見積もり」と定義しており、仕様どおりの挙動である。

しかし多くのメニューバー監視アプリがこの値をそのまま「空き容量」として使っているため、
OS 側のパージ可能領域の見積もりが狂うと、**表示が実態から大きく外れる**。

実際に手元の 2TB Mac で、次の状態が発生した。

| 取得方法 | 空き容量 | 使用率の表示 |
|---|---|---|
| `statfs(2)` / `df`（実測） | 547.6 GB | **72.6%** |
| `volumeAvailableCapacityForImportantUsage` | 1,853.4 GB | **7.1%** |

原因は APFS が `com.apple.fspurgeable_document` として **1,298.93 GB** を
「パージ可能」と申告していたこと（CacheDelete framework の
`CacheDeleteCopyItemizedPurgeableSpace` で内訳を確認）。
Time Machine のローカルスナップショットも iCloud の最適化も無効な環境で発生した。

この状態では、実際に 1.4TB 使っているディスクが「7% 使用中」と表示される。
検証した複数のメニューバーアプリが同じ値を出したため、
**実測値だけを見る自前のメーター**を作ることにした。

## 仕様

- **ストレージ**: `statfs(2)` のみを使用。`df` と一致する値を表示する
  - `Used = (f_blocks - f_bfree) * f_bsize`
  - `Avail = f_bavail * f_bsize`
  - `Capacity% = Used / (Used + Avail)`
- **メモリ**: `host_statistics64(HOST_VM_INFO64)` を使用
  - `使用中 = アプリ + Wired + 圧縮済み`（ファイルキャッシュを含めない）
  - スワップ使用量は `sysctl vm.swapusage`
- **単位**: ストレージは10進（1 TB = 10^12 bytes、Apple のカタログ表記に合わせる）、
  メモリは2進（1 GB = 2^30 bytes、RAM の慣習に合わせる）
- 5秒ごとに更新。メニューバーは **使用率 / 空き / 使用量** をクリックで切り替え（設定は保存される）
- メニューバーの描画はテンプレート画像として自前でレンダリングし、ライト／ダークに自動追従する

## ビルド

Xcode は不要。Command Line Tools があればよい。

```bash
./build.sh
```

`ストレージ・メモリ実表示.app` が生成される。`~/Applications` に置いて起動する。

アイコンを作り直す場合:

```bash
swift makeicon.swift AppIcon.iconset && iconutil -c icns AppIcon.iconset -o AppIcon.icns
```

## 動作環境

macOS 12 以降（Apple Silicon）。macOS 15.7.1 で動作確認。

## ライセンス

MIT License

---

## English summary

A macOS menu bar meter that shows **real** disk and memory usage.

Many menu bar monitors read `volumeAvailableCapacityForImportantUsageKey`, which returns
free space **plus purgeable space** — an optimistic estimate, by design. When the OS's
purgeable estimate goes wrong, those apps can be off by more than a terabyte. On the machine
this was written for, a disk with 547 GB actually free reported 1,853 GB available, so
monitors displayed "7% used" for a drive that was 72.6% full.

This app uses `statfs(2)` for disk (matching `df`) and `host_statistics64` for memory,
so the numbers always match the command line.
