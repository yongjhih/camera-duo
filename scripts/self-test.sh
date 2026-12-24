#!/usr/bin/env bash
set -euo pipefail

# One-command automated self-test gate for CameraDuo:
# 1) SwiftPM unit, concurrency, orientation, horizon level & form-factor tests + LCOV/covpages
# 2) Xcode iOS Simulator integration (CameraDuoAppTests) + XCUITest E2E (CameraDuoUITests)
# 3) Optional physical iPhone hardware + XCUITest E2E (--device or TEST_PHYSICAL_DEVICE=1)
# 4) Impeccable web/design lint & ai-proxy MCP Pages doctor checks

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

RUN_DEVICE=0
for arg in "$@"; do
  case "${arg}" in
    --device) RUN_DEVICE=1 ;;
  esac
done
if [[ "${TEST_PHYSICAL_DEVICE:-0}" == "1" ]]; then
  RUN_DEVICE=1
fi

echo "==> [1/5] Running CameraDuoCore Swift unit tests & coverage..."
./scripts/coverage.sh

echo "==> [2/5] Running native Apple CNObjectTracker + ViTTrack 5-phase tracking E2E benchmark..."
./scripts/tracking-e2e-benchmark.sh

echo "==> [3/5] Running Xcode iOS Simulator integration + XCUITest E2E suite..."
SIM_UDID="${SIMULATOR_UDID:-}"
if [[ -z "${SIM_UDID}" ]]; then
  SIM_UDID="$(xcrun simctl list devices available | grep -E "iPhone 1[5678] Pro\b" | head -n 1 | sed -E 's/.*\(([0-9A-Fa-f-]+)\).*/\1/' || true)"
fi
if [[ -z "${SIM_UDID}" ]]; then
  SIM_UDID="$(xcrun simctl list devices available | grep -E "iPhone " | head -n 1 | sed -E 's/.*\(([0-9A-Fa-f-]+)\).*/\1/' || true)"
fi
if [[ -z "${SIM_UDID}" ]]; then
  echo "Error: No available iPhone Simulator found." >&2
  exit 1
fi
echo "    Using Simulator UDID: ${SIM_UDID}"

xcodebuild test \
  -project CameraDuo.xcodeproj \
  -scheme CameraDuo \
  -destination "id=${SIM_UDID}" \
  -derivedDataPath build/TestDerivedDataSim \
  CODE_SIGNING_ALLOWED=NO < /dev/null

if [[ "${RUN_DEVICE}" == "1" ]]; then
  echo "==> [2b/4] Running hardware integration + XCUITest E2E on physical iPhone..."
  DEVICE_UDID="${PHYSICAL_DEVICE_UDID:-}"
  if [[ -z "${DEVICE_UDID}" ]]; then
    DEVICE_UDID="$(xcrun devicectl list devices 2>/dev/null | grep "physical" | grep "connected" | head -n 1 | grep -Eo '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9A-Fa-f-]{36}' | head -n 1 || true)"
  fi
  if [[ -z "${DEVICE_UDID}" ]]; then
    echo "Warning: No connected physical iPhone found; skipping --device pass." >&2
  else
    echo "    Using Physical iPhone UDID: ${DEVICE_UDID}"
    xcodebuild test \
      -project CameraDuo.xcodeproj \
      -scheme CameraDuo \
      -destination "id=${DEVICE_UDID}" \
      -derivedDataPath build/TestDerivedDataDevice \
      -collect-test-diagnostics never \
      -allowProvisioningUpdates < /dev/null
  fi
fi

echo "==> [3/4] Running Impeccable static audit (if installed)..."
if command -v impeccable >/dev/null 2>&1; then
  FINDINGS="$(impeccable detect --json docs/index.html docs/mcp.html)"
  echo "    impeccable detect: ${FINDINGS}"
  if [[ "${FINDINGS}" != "[]" ]]; then
    echo "Error: impeccable detect reported findings." >&2
    exit 1
  fi
else
  echo "    impeccable CLI not installed; skipping."
fi

echo "==> [4/4] Running ai-proxy MCP Pages doctor (if installed)..."
if command -v ai-proxy >/dev/null 2>&1; then
  ai-proxy doctor --dir docs
  ai-proxy doctor --dir docs/covpages
else
  echo "    ai-proxy CLI not installed; skipping."
fi

echo "✅ CameraDuo self-test gate PASSED!"
