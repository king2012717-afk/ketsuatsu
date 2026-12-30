#!/bin/sh
# 「使い方・よくある質問」の同梱の控えを、公式サイトの内容から写し直す（仕様書 2-25）。
# Archive の前に必ず実行し、変わっていたらコミットする。控えを手で書き換えない。
#
#   Tools/sync_manual.sh                 … 公式サイト（配信中の内容）から
#   Tools/sync_manual.sh <ja.json の場所> … マージ前の PR のブランチで npm run build した
#                                          dist/data/manuals/ketsuatsu-record/ja.json から
#   Tools/sync_manual.sh --check         … 書き換えずに、公式サイトと同じかだけ確かめる
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
URL="https://yutaroulabs.com/data/manuals/ketsuatsu-record/ja.json"
DEST="$ROOT/Ketsuatsu/Manual/manual-ketsuatsu-record-ja.json"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

case "${1:-}" in
  ""|--check) curl -fsS --proto '=https' --max-time 30 "$URL" -o "$TMP" ;;
  *) cp "$1" "$TMP" ;;
esac

python3 - "$TMP" <<'PY'
import json, re, sys
feed = json.load(open(sys.argv[1], encoding="utf-8"))
assert feed["schema"] == "yl-manual-1" and feed["app"] == "ketsuatsu-record" and feed["lang"] == "ja", "別のマニュアルです"
assert re.fullmatch(r"\d{4}-\d{2}-\d{2}", feed["updatedAt"]), "updatedAt の形が違います"
ids = [s["id"] for s in feed["sections"]]
assert ids and len(ids) == len(set(ids)), "節の id が無いか、重なっています"
for s in feed["sections"]:
    assert s["title"] and s["body"] and 3 <= len(s["phrases"]) <= 6, "節 %s の中身が足りません" % s["id"]
# アプリの中から直接開く節
for needed in ("start", "trouble"):
    assert needed in ids, "節 %s がありません（アプリの中から開いています）" % needed
print("updatedAt %s・%d 節" % (feed["updatedAt"], len(ids)))
PY

if cmp -s "$TMP" "$DEST"; then
  echo "同梱の控えは同じ内容です"
elif [ "${1:-}" = "--check" ]; then
  echo "同梱の控えが公式サイトと違います。Tools/sync_manual.sh で写し直してください" >&2
  exit 1
else
  cp "$TMP" "$DEST"
  echo "同梱の控えを写し直しました。⌘U で「言葉で探す」のテストを通してからコミットしてください"
fi
