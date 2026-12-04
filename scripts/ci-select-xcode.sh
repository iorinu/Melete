#!/bin/zsh
# CI（GitHub Actions）で、実行環境に入っているXcodeのうち一番新しい正式版を選ぶ。
# ベータ・RC（名前に beta や RC を含むもの）は使わない。選んだ DEVELOPER_DIR を標準出力に「KEY=値」の形で出す
# （ワークフローで $GITHUB_ENV に追記して、以後の手順で使う）。
set -euo pipefail

candidates=()
for app in /Applications/Xcode_*.app(N/) /Applications/Xcode.app(N/); do
  name=${app:t:r}
  # 例: Xcode_26.6 → 26.6。版の番号だけの名前（正式版）に限る
  if [[ "$name" =~ '^Xcode_[0-9]+(\.[0-9]+)*$' ]]; then
    candidates+=("${name#Xcode_} $app")
  fi
done
if (( ${#candidates} == 0 )); then
  # 版の付いた名前が無ければ、既定の Xcode.app を使う
  [[ -d /Applications/Xcode.app ]] || { echo "Xcodeが見つかりません" >&2; exit 1; }
  echo "DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer"
  exit 0
fi
newest=$(printf '%s\n' "${candidates[@]}" | sort -t. -k1,1n -k2,2n -k3,3n | tail -1)
echo "DEVELOPER_DIR=${newest#* }/Contents/Developer"
