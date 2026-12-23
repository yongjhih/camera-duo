#!/usr/bin/env bash
set -euo pipefail

# Build Spatially.ipa with "auto-sign whenever possible" (能簽就簽) behavior:
#   1. Uses explicit DEVELOPMENT_TEAM / SIGNING_IDENTITY if set.
#   2. Otherwise auto-detects any valid Apple Development / Distribution identity
#      in the local macOS keychain and extracts its Team ID.
#   3. Falls back cleanly to an unsigned / ad-hoc Payload .ipa ready for
#      SideStore / AltStore / Sideloadly when no Apple signing identity exists.

BUILD_DIR="${BUILD_DIR:-build}"
ARCHIVE_PATH="${BUILD_DIR}/Spatially.xcarchive"
EXPORT_DIR="${BUILD_DIR}/export"
IPA_DIR="${BUILD_DIR}/ipa"
SCHEME="Spatially"
SIGN_MODE="unsigned-adhoc"

rm -rf "${ARCHIVE_PATH}" "${EXPORT_DIR}" "${IPA_DIR}" "${BUILD_DIR}/Spatially.ipa" "${BUILD_DIR}/Spatially.ipa.sha256"
mkdir -p "${BUILD_DIR}"

# Auto-detect local signing identity & REAL Apple Developer Team ID (OU) if not explicitly specified
DETECTED_IDENTITY=""
CERT_FINGERPRINT=""
if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
  IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
  DETECTED_LINE="$(printf '%s\n' "${IDENTITIES}" | grep -E 'Apple (Distribution|Development)|iPhone (Distribution|Developer)' | head -n 1 || true)"
  if [[ -n "${DETECTED_LINE}" ]]; then
    DETECTED_IDENTITY="$(printf '%s' "${DETECTED_LINE}" | sed -E 's/.*"([^"]+)".*/\1/')"
    CERT_PEM="$(security find-certificate -c "${DETECTED_IDENTITY}" -p 2>/dev/null || true)"
    if [[ -n "${CERT_PEM}" ]]; then
      CERT_SUBJECT="$(printf '%s\n' "${CERT_PEM}" | openssl x509 -noout -subject 2>/dev/null || true)"
      CERT_FINGERPRINT="$(printf '%s\n' "${CERT_PEM}" | openssl x509 -noout -fingerprint -sha256 2>/dev/null | sed 's/.*=//' || true)"
      DETECTED_OU="$(printf '%s' "${CERT_SUBJECT}" | sed -nE 's/.*OU[[:space:]]*=[[:space:]]*([A-Z0-9]{10}).*/\1/p' || true)"
      if [[ "${DETECTED_OU}" =~ ^[A-Z0-9]{10}$ ]]; then
        DEVELOPMENT_TEAM="${DETECTED_OU}"
      fi
    fi
    if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
      DETECTED_TEAM="$(printf '%s' "${DETECTED_IDENTITY}" | sed -E 's/.*\(([A-Z0-9]{10})\).*/\1/' || true)"
      if [[ "${DETECTED_TEAM}" =~ ^[A-Z0-9]{10}$ ]]; then
        DEVELOPMENT_TEAM="${DETECTED_TEAM}"
      fi
    fi
    if [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
      echo "Auto-detected personal code signing identity: ${DETECTED_IDENTITY} (Team OU: ${DEVELOPMENT_TEAM})"
    fi
  fi
fi

if [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
  EXPORT_METHOD="${EXPORT_METHOD:-development}"
  if [[ "${DETECTED_IDENTITY:-${SIGNING_IDENTITY:-}}" == *"Distribution"* ]]; then
    EXPORT_METHOD="${EXPORT_METHOD:-ad-hoc}"
  fi

  echo "Archiving signed Spatially.xcarchive (Team: ${DEVELOPMENT_TEAM}, Method: ${EXPORT_METHOD})..."
  ARCHIVE_ARGS=(
    archive
    -project Spatially.xcodeproj
    -scheme "${SCHEME}"
    -configuration Release
    -destination "generic/platform=iOS"
    -archivePath "${ARCHIVE_PATH}"
    DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM}"
  )

  if [[ -n "${PROVISIONING_PROFILE_SPECIFIER:-}" ]]; then
    ARCHIVE_ARGS+=(
      CODE_SIGN_STYLE=Manual
      PROVISIONING_PROFILE_SPECIFIER="${PROVISIONING_PROFILE_SPECIFIER}"
      CODE_SIGN_IDENTITY="${SIGNING_IDENTITY:-Apple Distribution}"
    )
  else
    ARCHIVE_ARGS+=(
      CODE_SIGN_STYLE=Automatic
      -allowProvisioningUpdates
    )
  fi

  if xcodebuild "${ARCHIVE_ARGS[@]}"; then
    SIGN_MODE="signed"
    cat > "${BUILD_DIR}/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>${EXPORT_METHOD}</string>
  <key>teamID</key>
  <string>${DEVELOPMENT_TEAM}</string>
  <key>signingStyle</key>
  <string>$( [[ -n "${PROVISIONING_PROFILE_SPECIFIER:-}" ]] && echo "manual" || echo "automatic" )</string>
  <key>compileBitcode</key>
  <false/>
</dict>
</plist>
EOF

    if xcodebuild -exportArchive \
      -archivePath "${ARCHIVE_PATH}" \
      -exportOptionsPlist "${BUILD_DIR}/ExportOptions.plist" \
      -exportPath "${EXPORT_DIR}" \
      -allowProvisioningUpdates && [[ -f "${EXPORT_DIR}/${SCHEME}.ipa" ]]; then
      cp "${EXPORT_DIR}/${SCHEME}.ipa" "${BUILD_DIR}/Spatially.ipa"
    else
      echo "Note: -exportArchive unavailable in this environment; packaging signed .app directly into .ipa..."
    fi
  else
    echo "Signed archive failed (missing provisioning profile); falling back to unsigned/ad-hoc .ipa..."
    SIGN_MODE="unsigned-adhoc"
  fi
fi

if [[ ! -f "${BUILD_DIR}/Spatially.ipa" ]]; then
  if [[ "${SIGN_MODE}" != "signed" ]]; then
    echo "Archiving unsigned Spatially.xcarchive (SideStore / AltStore / Sideloadly ready)..."
    xcodebuild archive \
      -project Spatially.xcodeproj \
      -scheme "${SCHEME}" \
      -configuration Release \
      -destination "generic/platform=iOS" \
      -archivePath "${ARCHIVE_PATH}" \
      DEVELOPMENT_TEAM="" \
      CODE_SIGNING_ALLOWED=NO \
      CODE_SIGNING_REQUIRED=NO \
      CODE_SIGN_IDENTITY=""
  fi

  APP_PATH="${ARCHIVE_PATH}/Products/Applications/Spatially.app"
  mkdir -p "${IPA_DIR}/Payload"
  cp -R "${APP_PATH}" "${IPA_DIR}/Payload/"

  if [[ "${SIGN_MODE}" == "unsigned-adhoc" ]] && command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "${IPA_DIR}/Payload/Spatially.app" >/dev/null 2>&1 || true
  fi

  (cd "${IPA_DIR}" && zip -qry "../Spatially.ipa" Payload)
fi

(cd "${BUILD_DIR}" && shasum -a 256 Spatially.ipa > Spatially.ipa.sha256)

# Verify cryptographic signature & write human-verifiable signature manifest to deter tampering
SIGINFO_PATH="${BUILD_DIR}/Spatially.ipa.siginfo.txt"
VERIFY_APP="${ARCHIVE_PATH}/Products/Applications/Spatially.app"
{
  echo "SIGN_MODE=${SIGN_MODE}"
  echo "TEAM_ID=${DEVELOPMENT_TEAM:-unsigned}"
  echo "SIGNING_IDENTITY=${DETECTED_IDENTITY:-${SIGNING_IDENTITY:-ad-hoc}}"
  echo "CERT_SHA256_FINGERPRINT=${CERT_FINGERPRINT:-none}"
  echo "IPA_SHA256=$(awk '{print $1}' "${BUILD_DIR}/Spatially.ipa.sha256")"
  if [[ -d "${VERIFY_APP}" ]] && command -v codesign >/dev/null 2>&1; then
    echo "--- codesign -dv ---"
    codesign -dv --verbose=2 "${VERIFY_APP}" 2>&1 | grep -E "Identifier=|Authority=|TeamIdentifier=|CDHash=|Signature=" || true
  fi
} > "${SIGINFO_PATH}"

if [[ "${SIGN_MODE}" == "signed" ]] && [[ -d "${VERIFY_APP}" ]] && command -v codesign >/dev/null 2>&1; then
  codesign --verify --deep --strict "${VERIFY_APP}" && echo "Verified strict codesign integrity on Spatially.app"
fi

echo "SIGN_MODE=${SIGN_MODE}"
echo "Built ${BUILD_DIR}/Spatially.ipa ($(du -h "${BUILD_DIR}/Spatially.ipa" | awk '{print $1}'))"
cat "${BUILD_DIR}/Spatially.ipa.sha256"
cat "${SIGINFO_PATH}"
