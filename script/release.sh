#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version=""
push_release=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --push) push_release=true; shift ;;
    -h|--help)
      printf 'Usage: %s <version> [--push]\nExample: %s 2.1.0 --push\n' "$0" "$0"
      exit 0
      ;;
    *)
      if [[ -z "$version" ]]; then version="${1#v}"; shift
      else printf 'Unexpected argument: %s\n' "$1" >&2; exit 2; fi
      ;;
  esac
done

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'Usage: %s <X.Y.Z> [--push]\n' "$0" >&2
  exit 2
fi

tag="v$version"
cd "$project_root"
if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
  printf 'Tag %s already exists.\n' "$tag" >&2
  exit 1
fi

IFS=. read -r v_major v_minor v_patch <<< "$version"
build_number="$((10#$v_major * 10000 + 10#$v_minor * 100 + 10#$v_patch))"

printf '%s\n' "$version" > "$project_root/VERSION"
/usr/bin/python3 - "$project_root" "$version" "$build_number" <<'PY'
import plistlib
import sys
from pathlib import Path
root, short_ver, bundle_ver = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
for name in ('CodexUsageInfo.plist', 'SettingsInfo.plist'):
    path = root / name
    data = plistlib.loads(path.read_bytes())
    data['CFBundleShortVersionString'] = short_ver
    data['CFBundleVersion'] = bundle_ver
    path.write_bytes(plistlib.dumps(data))
PY

python3 -m unittest discover -s . -p 'test_*.py' -v
git add VERSION CodexUsageInfo.plist SettingsInfo.plist
python3 script/check_privacy.py

if ! git diff --cached --quiet; then
  git commit -m "release: $tag"
fi
git tag -a "$tag" -m "Release $tag"
printf 'Created tag %s.\n' "$tag"

if [[ "$push_release" == true ]]; then
  git push origin HEAD
  git push origin "$tag"
  printf 'Pushed commit and tag %s; GitHub Actions will build and publish the release.\n' "$tag"
else
  printf 'Run `git push origin HEAD && git push origin %s` to publish on GitHub Releases.\n' "$tag"
fi
