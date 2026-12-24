#!/usr/bin/env bash
set -euo pipefail

# Runs Swift unit tests with LLVM coverage, exports normalized coverage/lcov.info,
# and optionally builds docs/covpages via covpages.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

mkdir -p coverage

echo "Running swift test --enable-code-coverage..."
swift test --enable-code-coverage

BIN_PATH="$(swift build --show-bin-path)"
PROFDATA="${BIN_PATH}/codecov/default.profdata"

if [[ "$(uname -s)" == "Darwin" ]]; then
  if [[ -f "${BIN_PATH}/CameraDuoCoreTests.xctest/Contents/MacOS/CameraDuoCoreTests" ]]; then
    TEST_BIN="${BIN_PATH}/CameraDuoCoreTests.xctest/Contents/MacOS/CameraDuoCoreTests"
  else
    TEST_BIN="${BIN_PATH}/CameraDuoPackageTests.xctest/Contents/MacOS/CameraDuoPackageTests"
  fi
  LLVM_COV=(xcrun llvm-cov)
else
  if [[ -f "${BIN_PATH}/CameraDuoCoreTests.xctest" ]]; then
    TEST_BIN="${BIN_PATH}/CameraDuoCoreTests.xctest"
  else
    TEST_BIN="${BIN_PATH}/CameraDuoPackageTests.xctest"
  fi
  LLVM_COV=(llvm-cov)
fi

if [[ ! -f "${PROFDATA}" ]]; then
  echo "Error: profdata not found at ${PROFDATA}" >&2
  exit 1
fi

echo "Exporting LCOV to coverage/lcov.info..."
"${LLVM_COV[@]}" export \
  -format=lcov \
  -instr-profile="${PROFDATA}" \
  -ignore-filename-regex='\.build/|Tests/' \
  "${TEST_BIN}" > coverage/lcov.info

# Normalize absolute repo paths to repository-relative paths for clean covpages display
sed -i.bak "s|SF:${ROOT_DIR}/|SF:|g" coverage/lcov.info && rm -f coverage/lcov.info.bak

echo "Coverage summary:"
"${LLVM_COV[@]}" report \
  -instr-profile="${PROFDATA}" \
  -ignore-filename-regex='\.build/|Tests/' \
  "${TEST_BIN}"

if [[ "${GENERATE_COVPAGES:-1}" == "1" ]]; then
  COVPAGES_CMD=()
  if [[ -f "/Users/yongjhih/works/covpages/bin/covpages.js" ]]; then
    COVPAGES_CMD=(node /Users/yongjhih/works/covpages/bin/covpages.js)
  elif command -v covpages >/dev/null 2>&1; then
    COVPAGES_CMD=(covpages)
  else
    COVPAGES_CMD=(npx -y covpages)
  fi

  COMMIT_SHA="$(git rev-parse --verify HEAD 2>/dev/null || echo '0000000')"
  BRANCH_NAME="$(git symbolic-ref --short HEAD 2>/dev/null || echo 'main')"
  COMMIT_MSG="$(git log -1 --pretty=%s 2>/dev/null || echo 'Initial coverage report')"

  echo "Generating docs/covpages report..."
  "${COVPAGES_CMD[@]}" generate \
    --input coverage/lcov.info \
    --output docs/covpages \
    --commit "${COMMIT_SHA}" \
    --branch "${BRANCH_NAME}" \
    --message "${COMMIT_MSG}" \
    --repo "yongjhih/camera-duo" \
    --title "CameraDuo Coverage" \
    --base-url "/camera-duo/covpages/" \
    --save-raw \
    --mcp

  cp docs/covpages/badge.svg docs/badge.svg
  touch docs/.nojekyll
fi
