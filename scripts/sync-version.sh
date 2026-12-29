#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT_FILE="$ROOT_DIR/R-Markdown.xcodeproj/project.pbxproj"

usage() {
  cat <<'USAGE'
Usage:
  scripts/sync-version.sh <version> [build]
  scripts/sync-version.sh --check [expected-version]

Examples:
  scripts/sync-version.sh 1.6
  scripts/sync-version.sh 1.6 8
  scripts/sync-version.sh --check 1.6

If build is omitted, the script increments the current Xcode build number by 1.
This script only updates the Xcode project version fields.
USAGE
}

fail() {
  echo "error: $*" >&2
  exit 1
}

validate_version() {
  [[ "$1" =~ ^[0-9]+([.][0-9]+){1,2}$ ]] || fail "version must look like 1.2 or 1.2.1"
}

validate_build() {
  [[ "$1" =~ ^[0-9]+$ ]] || fail "build must be a positive integer"
  [[ "$1" -gt 0 ]] || fail "build must be greater than 0"
}

project_marketing_versions() {
  awk -F'= ' '/MARKETING_VERSION = / { gsub(/;| /, "", $2); print $2 }' "$PROJECT_FILE" | sort -u
}

project_build_versions() {
  awk -F'= ' '/CURRENT_PROJECT_VERSION = / { gsub(/;| /, "", $2); print $2 }' "$PROJECT_FILE" | sort -u
}

single_project_marketing_version() {
  local versions
  versions="$(project_marketing_versions | paste -sd ',' -)"
  [[ -n "$versions" ]] || fail "no MARKETING_VERSION found in Xcode project"
  [[ "$versions" != *,* ]] || fail "multiple Xcode marketing versions found: $versions"
  echo "$versions"
}

single_project_build_version() {
  local builds
  builds="$(project_build_versions | paste -sd ',' -)"
  [[ -n "$builds" ]] || fail "no CURRENT_PROJECT_VERSION found in Xcode project"
  [[ "$builds" != *,* ]] || fail "multiple Xcode build versions found: $builds"
  validate_build "$builds"
  echo "$builds"
}

check_versions() {
  local current_version current_build expected_version="${1:-}"
  current_version="$(single_project_marketing_version)"
  current_build="$(single_project_build_version)"

  if [[ -n "$expected_version" ]]; then
    validate_version "$expected_version"
    [[ "$current_version" == "$expected_version" ]] || fail "Xcode version is $current_version, expected $expected_version"
  fi

  echo "Version check passed: $current_version ($current_build)"
}

set_versions() {
  local version="$1"
  local build="${2:-}"

  validate_version "$version"
  if [[ -z "$build" ]]; then
    build="$(( $(single_project_build_version) + 1 ))"
  fi
  validate_build "$build"

  perl -0pi -e "s/CURRENT_PROJECT_VERSION = [0-9]+;/CURRENT_PROJECT_VERSION = $build;/g; s/MARKETING_VERSION = [0-9.]+;/MARKETING_VERSION = $version;/g" "$PROJECT_FILE"

  check_versions "$version"
}

case "${1:-}" in
  "")
    usage
    exit 2
    ;;
  --help|-h)
    usage
    ;;
  --check)
    [[ $# -le 2 ]] || fail "--check accepts at most one expected version"
    check_versions "${2:-}"
    ;;
  *)
    [[ $# -le 2 ]] || fail "expected <version> [build]"
    set_versions "$1" "${2:-}"
    ;;
esac
