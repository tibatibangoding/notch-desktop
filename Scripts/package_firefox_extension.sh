#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXT_DIR="${REPO_ROOT}/CompanionExtension/ytmusic-bridge-firefox"
OUT_DIR="${REPO_ROOT}/build/extensions"

if [[ ! -f "${EXT_DIR}/manifest.json" ]]; then
  echo "ERROR: Missing ${EXT_DIR}/manifest.json" >&2
  exit 1
fi

echo "==> Validating manifest and required files..."
VERSION="$(node -e '
const fs = require("fs");
const path = require("path");
const extDir = process.argv[1];
const manifest = JSON.parse(fs.readFileSync(path.join(extDir, "manifest.json"), "utf8"));

if (manifest.manifest_version !== 2) {
  throw new Error("Expected manifest_version 2 for Zen/Firefox auto-granted localhost access");
}
const gecko = manifest.browser_specific_settings && manifest.browser_specific_settings.gecko;
if (!gecko || !gecko.id) {
  throw new Error("Missing browser_specific_settings.gecko.id");
}
if (!gecko.strict_min_version) {
  throw new Error("Missing browser_specific_settings.gecko.strict_min_version");
}
if (!gecko.data_collection_permissions || !Array.isArray(gecko.data_collection_permissions.required) || gecko.data_collection_permissions.required.length === 0) {
  throw new Error("Missing browser_specific_settings.gecko.data_collection_permissions.required");
}

const requiredFiles = [
  ...Object.values(manifest.icons || {}),
  ...(manifest.background?.scripts || []),
  ...(manifest.content_scripts || []).flatMap((cs) => cs.js || []),
  manifest.browser_action?.default_popup,
  ...Object.values(manifest.browser_action?.default_icon || {}),
  "popup.css",
  "popup.js"
].filter(Boolean);

for (const rel of new Set(requiredFiles)) {
  const full = path.join(extDir, rel);
  if (!fs.existsSync(full)) {
    throw new Error(`Missing referenced file: ${rel}`);
  }
}

process.stdout.write(String(manifest.version));
' "${EXT_DIR}")"

echo "==> Checking JS syntax (node --check)..."
node --check "${EXT_DIR}/background.js"
node --check "${EXT_DIR}/content.js"
node --check "${EXT_DIR}/popup.js"

echo "==> Running Mozilla addons-linter..."
LINT_JSON="$(npx --yes addons-linter --output json "${EXT_DIR}")"
node -e '
const report = JSON.parse(process.argv[1]);
const errors = report.errors || [];
const warnings = report.warnings || [];
const notices = report.notices || [];
console.log(`addons-linter: ${errors.length} error(s), ${warnings.length} warning(s), ${notices.length} notice(s)`);
for (const item of [...errors, ...warnings]) {
  console.error(`[${item.code}] ${item.message} (${item.file || "manifest.json"})`);
}
if (errors.length > 0 || warnings.length > 0) {
  process.exit(1);
}
' "${LINT_JSON}"

mkdir -p "${OUT_DIR}"
ZIP_PATH="${OUT_DIR}/tibatibanotch-ytmusic-bridge-firefox-${VERSION}.zip"
XPI_PATH="${OUT_DIR}/tibatibanotch-ytmusic-bridge-firefox-${VERSION}.xpi"
rm -f "${ZIP_PATH}" "${XPI_PATH}"

echo "==> Packaging ${ZIP_PATH}..."
(
  cd "${EXT_DIR}"
  zip -r -q "${ZIP_PATH}" . -x "*.DS_Store" "__MACOSX/*" "*.map" ".git*" "README.md"
)
cp "${ZIP_PATH}" "${XPI_PATH}"

echo "==> Archive contents:"
unzip -l "${ZIP_PATH}"

echo "==> SUCCESS:"
echo "    ZIP: ${ZIP_PATH}"
echo "    XPI: ${XPI_PATH}"
