#!/bin/zsh
# リリース前の確認。タグ（例: v0.1.0）とアプリの版の番号（project.yml の MARKETING_VERSION）が一致し、
# CHANGELOG.md にその版の節があって「unreleased」のままでないことを確かめる。
# 通ったら、その版の節（リリースノート）を第2引数のファイルに書き出す。
# 使い方: scripts/release-check.sh v0.1.0 notes.md
set -euo pipefail

tag=${1:?タグを指定してください（例: v0.1.0）}
notes=${2:?リリースノートの出力先を指定してください}
repo_root="${0:A:h:h}"

version=$(awk -F'"' '/^ *MARKETING_VERSION:/ {print $2; exit}' "$repo_root/project.yml")
[[ -n "$version" ]] || { echo "project.yml に MARKETING_VERSION がありません" >&2; exit 1; }
[[ "$tag" == "v$version" ]] || { echo "タグ（$tag）とアプリの版（$version）が一致しません" >&2; exit 1; }

heading=$(grep -E "^## ${version//./\\.}( |$)" "$repo_root/CHANGELOG.md" || true)
[[ -n "$heading" ]] || { echo "CHANGELOG.md に $version の節がありません" >&2; exit 1; }
[[ "$heading" != *unreleased* ]] || { echo "CHANGELOG.md の $version が unreleased のままです。日付に直してください" >&2; exit 1; }

# 見出しの次の行から、次の「## 」の見出しの前までを取り出す
awk -v heading="$heading" '
  $0 == heading { found = 1; next }
  found && /^## / { exit }
  found { print }
' "$repo_root/CHANGELOG.md" > "$notes"
echo "確認しました: $tag（$heading）"
