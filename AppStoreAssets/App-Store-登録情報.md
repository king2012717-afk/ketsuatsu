# うちの血圧記録 — App Store 登録情報

ストアに入力する文面の原本は `store-listing.md` です。このファイルには、提出したバージョンの記録と、
審査・公開後にやることを残します（仕様書 2-10・2-17・3-4・3-6）。

---

## 基本情報

| 項目 | 値 |
|---|---|
| アプリ名 | うちの血圧記録 |
| Bundle ID | `com.example.Ketsuatsu`（App Store Connect の登録値と一致。2026-11-21 運営データで確認。登録済みのため変更しない） |
| 販売元 | Yutarou Nagano |
| 著作権 | 2026 YutarouNagano |
| サポートURL | https://yutaroulabs.com/support/ketsuatsu/ |
| マーケティングURL | https://yutaroulabs.com |
| App Store ID | 6799039547 |
| App Store URL | https://apps.apple.com/jp/app/id6799039547 |
| 価格 | 無料（広告あり・課金なし） |

---

## 提出記録

Archive は必ず `main` から作り、そのコミット SHA を記録します。記録した SHA は `main` から到達できなければなりません。

| Version | Build | Archive 元コミット（`main`） | 提出日 | 結果 |
|---|---|---|---|---|
| 1.0 | （未記録） | （未記録） | （未記録） | 公開済み |
| 1.2 | （未記録） | （未記録） | （未記録） | 配信中（2026年10月17日時点） |
| 1.3 | 1 | `37c9673` | （未提出） | App Store Connect で「NSUserTrackingUsageDescription があるのにトラッキングの申告がない」と止められた |
| 1.3 | 2 | `47b7e62` | 2026-10-17 | ITMS-91064（Invalid tracking information）で差し戻し |
| 1.3 | 3 | `923ccda`（推定：2026-11-21 時点で Mac の作業コピーが未変更のままこのコミットだった） | （未記録） | マニフェストを NSPrivacyTracking false・ドメインのキーなしに直したビルド。2026-10-19 に配信開始（App Store のバージョン履歴で確認） |
| 1.4 | 1 | `038fa5d`（Mac の作業コピーで確認：`main` の HEAD と一致、未保存の変更なし、Build 1。2026-11-24） | 2026-11-24 | **公開中**（公式サイトの表示で確認、2026-12-05）。公開日：不明（本人に確認）。評価のお願い（記録5件の保存後）、サブタイトル・キーワード・1枚目のスクリーンショットを変更。写真の読み取りを改善（液晶の数字を形から読む `SegmentDisplayReader`。斜めから撮った写真にも対応）。読み取りが合っていたかの計測（`photo_reading_saved`）。品質監査の指摘 8 件に対応（#7）。マニフェストを仕様書 2-13 の標準値に（デバイス ID・広告データの Tracking を true） |
| 1.5 | 1 | `a528254`（推定：PR #9 のマージコミット。2026-12-06 に Mac の `main` がこのコミットだったことを確認。Archive の直前の `git status` は未確認） | 2026-12-06 | **審査待ち**。仕様書 1-13（広告 SDK を SwiftUI の更新中に呼ばない）に対応。品質監査の指摘への対応（編集・削除の保存失敗の知らせ、ヘルスケアの UUID、形から読んだ値の確認表示、まとめて記録の連打と画像の読み込み）。ストア関係のファイルを `AppStoreAssets/` へ移動（#9） |

---

## 審査対応の記録

| 日付 | Version | 指摘・対応 |
|---|---|---|
| 2026-10-17 | 1.3 (1) | 提出前の確認で「アプリに NSUserTrackingUsageDescription が含まれているのに、App のプライバシーでトラッキングに使用するデータがない」と表示された。広告に使う 3 項目（デバイス ID・広告データ・製品の操作）を「トラッキングに使用：はい」に変更し、PrivacyInfo.xcprivacy も合わせた（ビルド 2） |
| 2026-10-17 | 1.3 (2) | アップロード後、ITMS-91064「NSPrivacyTracking must be true if NSPrivacyTrackingDomains isn't empty」で差し戻し。原因はアプリのマニフェストが `NSPrivacyTracking` true でトラッキング先ドメインが空だったこと（広告 SDK のマニフェストはいずれもドメインを宣言していない）。`NSPrivacyTracking` を false にし、`NSPrivacyTrackingDomains` のキーを削除、各データの Tracking も false に戻した（ビルド 3）。App Store Connect の「トラッキングに使用：はい」はそのまま |

---

## 1.4 の提出で確認すること（2026-11-24 提出）

提出は本人が行った。次の項目は、こちら（リポジトリ）からは確かめられないため、済んだらチェックを入れる。

- [x] Archive 元のコミットと Build を確定した（Mac で `git log --oneline -1`＝`038fa5d`、`git status --short`＝変更なし、`CURRENT_PROJECT_VERSION = 1`。2026-11-24）
- [ ] App Store Connect の「App のプライバシー」：「製品の操作」の「トラッキングに使用」を「いいえ」にした（デバイス ID・広告データは「はい」。仕様書 1-5）
- [ ] 公開しているプライバシーポリシーのページに、読み取り精度の集計の 1 行と最終更新日（2026年11月23日）を反映した（原本は `privacy-policy.md`）
- [ ] ヨーロッパ 42 地域の除外を `eu_guard.py --check` で確認した（ON=0・OFF=42・不明=0。仕様書 3-7）
- [ ] 開発端末を LevelPlay の Test devices に登録し、`docs/広告の動作確認手順.md` の「テストデバイス」欄に記入した
- [x] アップロードの検証（ITMS-91064 など）で差し戻しが無かった（1.4 が公開されたため。2026-12-05 確認）

## 1.5 の提出前に確認すること（2026-12-06 提出）

- [x] `main` に入ったあと、Mac で `git pull` し、Version 1.5 / Build 1 で Archive した（2026-12-06、Mac の `main` は `a528254`）
- [x] Mac で `xcodebuild test`（⌘U）が通る（2026-12-06、210 件・失敗 0。PR #9 の作業ブランチ `920510f` で実行。マージ後の `a528254` とコードは同じ）
- [x] 実機で確認した（2026-12-06、本人の報告「実機テストまで問題なかった」）。項目は次の 3 つ
- [x] 仕様書 1-13 の実機確認：1.4 を入れた実機に、削除せずに上書きで入れる。同意済みの状態で「起動 → アプリスイッチャーで終了 → 起動」を 3 回くり返して毎回開ける。設定で広告の選択を変えたあとも同じく開き直せる
- [x] 同意画面でどちらを選んでも ATT が出る（アプリを削除して入れ直し、両方で確かめる）
- [x] 写真をまとめて選んで記録できる（20 枚近く選んでも落ちない）。写真 1 枚の読み取りも従来どおりできる
- [ ] 1.4 の提出で確認すること（上）の未チェックの項目が済んでいる

---

## 品質監査で「直さない」と決めた指摘

| 監査ID | 指摘 | 判断 | 決めた日 |
|---|---|---|---|
| F7ecde36213（F36fbf60ac7 と同じ内容） | Debug ビルドでも本番の広告ユニットを要求する | **直さない。** 仕様書 1-6 が「ビルド構成（Debug／Release）で広告の出し分けはしない。動作確認は必ず登録済みテストデバイスで行う」と決めているため。代わりに、Debug では起動時に本番へ要求することとテストデバイスに登録する IDFV をコンソールに出し、`docs/広告の動作確認手順.md` に登録手順を書いた（PR #7） | 2026-12-05（本人） |
| Fe60bc61bdd | CI が手動実行のみで、main への push と PR で動かない | **対象外。** 費用を減らすため本人が決めた（2026-11-24）。ビルドとテストの確認は手元の Mac（`xcodebuild`）と Xcode Cloud で行う | 2026-11-24（本人） |

---

## 公開後にやること

- [ ] App Store の公開状態、Version、Build、正式な App Store URL を確認し、上の表に記入する
- [ ] Webサイト（`yutaroulabs-website`）の `src/content/apps/` の本アプリのページに、App Store URL・公開状態・Version・更新日を反映する
- [ ] サポートページとプライバシーポリシーのページが開け、相互リンクが正しいことを確認する
- [ ] `https://yutaroulabs.com/data/apps.json` に `published: true` で出力され、ほかのアプリのおすすめ欄に表示されることを確認する
- [ ] `docs/広告の動作確認手順.md` の「App Store 公開後にやること」（Unity の Store ID、LevelPlay の Live app 化）
- [ ] app-ads.txt の確認

### 1.5 が公開されたら

- [ ] 上の表の 1.5 の行を「公開中」に直し、公開日を書く
- [ ] 公式サイト（`yutaroulabs-website` の `src/content/apps/` の本アプリのページ）の版を 1.5 に、更新日を公開日にする。`https://yutaroulabs.com/data/apps.json` にも反映されたことを確かめる
- [ ] 消してよいブランチ（8 本）を GitHub の画面で消す（https://github.com/king2012717-afk/ketsuatsu/branches）。どれも中身は `main` に入っているか、`main` に入れてはいけない古い実装（2026-12-05 に確認）
  - `claude/blood-pressure-ios-app-q2p3tr`（#5〜#8。main に全部入っている）
  - `claude/v1.5-audit-20261205`（#9。main に入っている）
  - `claude/v1.4`（#4 で入り済み）
  - `claude/organize-20261121`（#3 で入り済み）
  - `claude/review-prompt-20261118`（#3 で入り済み。PR #2 は閉じた）
  - `chore/actions-manual-only-20261018`（#1 で入り済み）
  - `claude/yutaroulabs-launch-screen-audit-o0c6v0`（main に新しい版の起動画面がある）
  - `claude/medication-record-app-0n8dka`（AdMob 時代の広告実装。main に入れてはいけない）
  - あわせて、この記録の PR のブランチ（`claude/v1.5-submitted-20261206`）も、マージ後に消してよい

## 1.5 の公開の記録（2026-12-07 追記）

| 項目 | 内容 |
| --- | --- |
| 状態 | **配信中**（2026-12-07 06:55 JST、本人の App Store Connect のアプリ一覧で「iOS 1.5」に配信中の印を確認） |
| 公開日 | 2026-12-06 夜〜2026-12-07 06:55 JST の間。正確な日時は App Store Connect の「App Store › バージョン履歴」で確かめて書き直す |
| Version | 1.5（Build は上の提出の記録のとおり） |
| App Store ID | 6799039547 |
| App Store の URL | https://apps.apple.com/jp/app/id6799039547 |
| 公式サイト | 反映済み（12/7 6:07 の自動の取り込みで 1.5）。サイトの版は毎朝 6:00 JST の自動の取り込み（yutaroulabs-website の sync-appstore）で直るので、手で直さない |
