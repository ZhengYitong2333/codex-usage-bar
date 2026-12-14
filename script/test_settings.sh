#!/usr/bin/env bash
set -euo pipefail
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$project_root/.build/module-cache"
# Compile the production settings model and store without the app entrypoint.
/usr/bin/python3 - "$project_root" <<'PY'
import sys
from pathlib import Path
root = Path(sys.argv[1])
source = (root / 'SettingsStore.swift').read_text()
(root / '.build/SettingsTestSource.swift').write_text(source)
app = (root / 'CodexUsageApp.swift').read_text().split('// MARK: - Entry point')[0]
(root / '.build/SettingsAppTestSource.swift').write_text(app)
PY
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$project_root/.build/module-cache" \
  "$project_root/MenuBarRenderer.swift" "$project_root/MenuBarMetric.swift" "$project_root/Preferences.swift" "$project_root/UsageCountUp.swift" "$project_root/DeepSeek.swift" "$project_root/ClaudeUsage.swift" "$project_root/AntigravityUsage.swift" "$project_root/AppUpdater.swift" "$project_root/.build/SettingsTestSource.swift" \
  "$project_root/.build/SettingsAppTestSource.swift" \
  "$project_root/script/test_settings.swift" -o "$project_root/.build/test-settings"
"$project_root/.build/test-settings" "$project_root"
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$project_root/.build/module-cache" \
  "$project_root/MenuBarMetric.swift" "$project_root/MenuBarRenderer.swift" "$project_root/Preferences.swift" \
  "$project_root/UsageCountUp.swift" "$project_root/DeepSeek.swift" "$project_root/ClaudeUsage.swift" "$project_root/AntigravityUsage.swift" "$project_root/AppUpdater.swift" \
  "$project_root/SettingsStore.swift" "$project_root/SettingsView.swift" \
  "$project_root/SourceAccountSettings.swift" "$project_root/SettingsWindowLifecycle.swift" \
  "$project_root/script/test_settings_ui.swift" -o "$project_root/.build/test-settings-ui"
ditto "$project_root/Resources/Brands" "$project_root/.build/Brands"
"$project_root/.build/test-settings-ui" "$project_root"
