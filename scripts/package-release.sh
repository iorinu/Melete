#!/bin/zsh
# 配布用のzipを作る（GitHub Releases用。Developer IDの署名・公証はしない。簡易署名（ad-hoc）のまま）。
# 手順: Releaseでビルド → 版の番号・対応CPU・署名・同梱ファイルを確かめる → zipとSHA-256を dist/ に書き出す。
# 公開（タグ・GitHub Releaseの作成）はこのスクリプトでは行わない。
set -euo pipefail

repo_root="${0:A:h:h}"
cd "$repo_root"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

# コミットしていない変更があると、配布物とリポジトリの内容が食い違うので止める
if [[ -n "$(git status --porcelain)" ]]; then
  echo "コミットしていない変更があります。コミットしてから実行してください。" >&2
  exit 1
fi

build_root="$repo_root/build/release"
rm -rf "$build_root"
# 行き先を「どのMacでも」にして、Apple シリコンとIntelの両方を含むビルドにする
xcodebuild -project Melete.xcodeproj -scheme Melete -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$build_root" build >/dev/null
app="$build_root/Build/Products/Release/Melete.app"
[[ -d "$app" ]] || { echo "ビルドしたアプリが見つかりません: $app" >&2; exit 1; }

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$app/Contents/Info.plist")
archs=$(lipo -archs "$app/Contents/MacOS/Melete")
echo "版: $version（ビルド $build）  対応CPU: $archs"
[[ "$archs" == *arm64* && "$archs" == *x86_64* ]] || { echo "Apple シリコンとIntelの両方に対応していません" >&2; exit 1; }
codesign --verify --deep --strict "$app"
for file in LICENSE THIRD_PARTY_NOTICES.md; do
  [[ -f "$app/Contents/Resources/$file" ]] || { echo "$file が含まれていません" >&2; exit 1; }
done

dist="$repo_root/dist"
mkdir -p "$dist"
zip_path="$dist/Melete-$version.zip"
rm -f "$zip_path"
# ditto で拡張属性・署名を保ったままzipにする
ditto -c -k --keepParent "$app" "$zip_path"
(cd "$dist" && shasum -a 256 "${zip_path:t}" > "${zip_path:t}.sha256")
echo "書き出しました: $zip_path"
cat "$zip_path.sha256"
