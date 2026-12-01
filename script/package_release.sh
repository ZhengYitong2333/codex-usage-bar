#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version="$(tr -d '[:space:]' < "$project_root/VERSION")"
universal=true
out_dir="$project_root/dist/release"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) version="${2#v}"; shift 2 ;;
    --universal) universal=true; shift ;;
    --current-arch) universal=false; shift ;;
    --out-dir) out_dir="$2"; shift 2 ;;
    *) printf 'Usage: %s [--version X.Y.Z] [--universal|--current-arch] [--out-dir DIR]\n' "$0" >&2; exit 2 ;;
  esac
done

if [[ "$(uname -s)" != Darwin ]]; then
  printf 'Packaging requires macOS.\n' >&2
  exit 1
fi

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf 'Invalid version: %s (expected X.Y.Z)\n' "$version" >&2
  exit 1
fi

IFS=. read -r v_major v_minor v_patch <<< "$version"
build_number="$((10#$v_major * 10000 + 10#$v_minor * 100 + 10#$v_patch))"

build_dir="$project_root/.build/release-$version"
stage_root="$build_dir/codex-usage-bar-v$version-macos"
rm -rf "$build_dir"
mkdir -p "$build_dir/module-cache" "$stage_root/scripts" "$out_dir"

compile_binary() {
  local arch="$1" source="$2" output="$3"
  local flags=(
    -O -parse-as-library
    -target "${arch}-apple-macosx13.0"
    -module-cache-path "$build_dir/module-cache"
    "$project_root/UsageCountUp.swift"
    "$project_root/DeepSeek.swift"
    "$project_root/ClaudeUsage.swift"
    "$project_root/AntigravityUsage.swift"
    "$project_root/AppUpdater.swift"
    "$project_root/MenuBarRenderer.swift"
    "$project_root/MenuBarMetric.swift"
    "$project_root/Preferences.swift"
  )
  if [[ "$source" == SettingsApp.swift ]]; then
    flags+=(
      "$project_root/SettingsStore.swift"
      "$project_root/SettingsView.swift"
      "$project_root/SourceAccountSettings.swift"
      "$project_root/SettingsWindowLifecycle.swift"
    )
  fi
  xcrun swiftc "${flags[@]}" "$project_root/$source" -o "$output"
}

stamp_plist() {
  local src="$1" dst="$2"
  /usr/bin/python3 - "$src" "$dst" "$version" "$build_number" <<'PY'
import plistlib
import sys
from pathlib import Path
src, dst, short_ver, bundle_ver = sys.argv[1:5]
data = plistlib.loads(Path(src).read_bytes())
data['CFBundleShortVersionString'] = short_ver
data['CFBundleVersion'] = bundle_ver
Path(dst).write_bytes(plistlib.dumps(data))
PY
}

build_bundle() {
  local source="$1" plist="$2" bundle="$3" executable="$4"
  mkdir -p "$bundle/Contents/MacOS"
  if [[ "$universal" == true ]]; then
    compile_binary arm64 "$source" "$build_dir/${executable}-arm64"
    compile_binary x86_64 "$source" "$build_dir/${executable}-x86_64"
    /usr/bin/lipo -create "$build_dir/${executable}-arm64" "$build_dir/${executable}-x86_64" \
      -output "$bundle/Contents/MacOS/$executable"
  else
    compile_binary "$(uname -m)" "$source" "$bundle/Contents/MacOS/$executable"
  fi
  if [[ "$source" == SettingsApp.swift ]]; then
    mkdir -p "$bundle/Contents/Resources"
    /usr/bin/ditto "$project_root/Resources/Brands" "$bundle/Contents/Resources/Brands"
  fi
  stamp_plist "$project_root/$plist" "$bundle/Contents/Info.plist"
  /usr/bin/codesign --force --sign - "$bundle" >/dev/null 2>&1
}

build_bundle SettingsApp.swift SettingsInfo.plist "$stage_root/Codex Usage Settings.app" CodexUsageSettings
build_bundle CodexUsageApp.swift CodexUsageInfo.plist "$stage_root/Codex Usage.app" CodexUsage

for script_file in codex_usage.py opencode_usage.py deepseek_usage.py claude_usage.py antigravity_usage.py app_updater.py quota_api.py codex_routes.py settings.py metrics.py; do
  cp "$project_root/$script_file" "$stage_root/scripts/"
done
printf '%s\n' "$version" > "$stage_root/VERSION"

cat > "$stage_root/install_release.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
package_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
support_dir="$HOME/Library/Application Support/CodexUsage"
mkdir -p "$support_dir" "$HOME/Applications"
cp "$package_root/scripts/"*.py "$support_dir/"
cp "$package_root/VERSION" "$support_dir/VERSION"
pkill -x CodexUsageSettings 2>/dev/null || true
pkill -x CodexUsage 2>/dev/null || true
/usr/bin/ditto "$package_root/Codex Usage.app" "$HOME/Applications/Codex Usage.app"
/usr/bin/ditto "$package_root/Codex Usage Settings.app" "$HOME/Applications/Codex Usage Settings.app"
/usr/bin/xattr -dr com.apple.quarantine "$HOME/Applications/Codex Usage.app" "$HOME/Applications/Codex Usage Settings.app" 2>/dev/null || true
/usr/bin/open "$HOME/Applications/Codex Usage.app"
printf '已安装 Codex Usage v%s。\n' "$(cat "$package_root/VERSION")"
EOF
chmod +x "$stage_root/install_release.sh"

archive_name="codex-usage-bar-v${version}-macos.zip"
archive_path="$out_dir/$archive_name"
rm -f "$archive_path" "$archive_path.sha256"
/usr/bin/ditto -ck --keepParent "$stage_root" "$archive_path"
(cd "$out_dir" && /usr/bin/shasum -a 256 "$archive_name" > "${archive_name}.sha256")

printf 'Packaged %s\n' "$archive_path"
cat "${archive_path}.sha256"
