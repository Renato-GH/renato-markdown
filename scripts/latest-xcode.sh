#!/usr/bin/env bash
# 输出指定大版本中最新的非 beta 版 Xcode.app 路径，供 CI 选用。
# 须兼容 bash 3.2（GitHub macOS runner 自带版本）。
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage:
  scripts/latest-xcode.sh <major> [search-dir]

Example:
  scripts/latest-xcode.sh 27

search-dir defaults to /Applications.
USAGE
}

fail() {
  echo "error: $*" >&2
  exit 1
}

if [[ $# -lt 1 || $# -gt 2 ]]; then
  usage >&2
  exit 1
fi

MAJOR="$1"
SEARCH_DIR="${2:-/Applications}"
[[ "$MAJOR" =~ ^[0-9]+$ ]] || fail "major must be a number like 27"

candidates=""
for app in "$SEARCH_DIR"/Xcode*.app; do
  # 只看真实目录：runner 会给 beta 版挂 Xcode_27.2.app 这类软链接，从名字看不出是 beta
  if [[ ! -d "$app" || -L "$app" ]]; then continue; fi
  case "$(basename "$app")" in
    *[Bb]eta*) continue ;;
  esac
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/version.plist" 2>/dev/null)" || continue
  if [[ "$version" == "$MAJOR" || "$version" == "$MAJOR".* ]]; then
    candidates+="$version"$'\t'"$app"$'\n'
  fi
done

[[ -n "$candidates" ]] || fail "no non-beta Xcode $MAJOR found in $SEARCH_DIR"
printf '%s' "$candidates" | sort -t $'\t' -k1,1V | tail -n 1 | cut -f2
