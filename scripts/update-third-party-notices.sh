#!/bin/zsh
# 使っているライブラリ（Swift Package）のライセンスと NOTICE を THIRD_PARTY_NOTICES.md にまとめる。
# Xcodeが取得したパッケージのソース（DerivedData の SourcePackages/checkouts）から読む。
# 依存のバージョンを変えたら、ビルドしてからこのスクリプトを実行し、生成されたファイルをコミットする。
set -euo pipefail

repo_root="${0:A:h:h}"
resolved="$repo_root/Melete.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
build_dir=$(DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} \
  xcodebuild -project "$repo_root/Melete.xcodeproj" -scheme Melete -showBuildSettings 2>/dev/null \
  | awk -F' = ' '/^ *BUILD_DIR = /{print $2; exit}')
checkouts="${build_dir%/Build/Products}/SourcePackages/checkouts"
[[ -d "$checkouts" ]] || { echo "パッケージのソースが見つかりません。先にビルドしてください: $checkouts" >&2; exit 1; }

output="$repo_root/THIRD_PARTY_NOTICES.md"
{
  echo "# Third-party notices"
  echo
  echo "Melete includes the following open-source software. Each is licensed under the license shown below."
  echo "Meleteは、次のオープンソースソフトウェアを含みます。それぞれ下に示すライセンスで提供されています。"
  echo
  # Package.resolved から名前・URL・バージョンを順に読む
  python3 - "$resolved" <<'PY' | while IFS=$'\t' read -r identity location version; do
import json, sys
for pin in json.load(open(sys.argv[1]))["pins"]:
    print(pin["identity"], pin["location"], pin["state"].get("version", pin["state"].get("revision", "")), sep="\t")
PY
    # フォルダ名は大文字小文字が違うことがある（JOSESwift と joseswift）ので、小文字にして比べる
    dir=""
    for candidate in "$checkouts"/*(/); do
      if [[ "${candidate:t:l}" == "$identity" ]]; then dir="$candidate"; break; fi
    done
    [[ -n "$dir" ]] || { echo "ソースが見つかりません: $identity" >&2; exit 1; }
    echo "## ${dir:t} $version"
    echo
    echo "$location"
    echo
    for file in "$dir"/LICENSE* "$dir"/NOTICE*(N); do
      echo "### ${file:t}"
      echo
      echo '```'
      cat "$file"
      echo '```'
      echo
    done
  done
} > "$output"
echo "書き出しました: $output"
