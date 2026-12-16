#!/bin/bash
# Offline. Optionally supply the verified dev host installation.json as $1.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swiftc -whole-module-optimization -parse-as-library -D DEBUG \
  -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$work/modules}" \
  Feather/Utilities/{ZagAppleIDMaintenancePolicy,ZagDeviceWording,ZagDeviceFamilyPolicy,ZagEntitlementCompatibility,AnyCodable}.swift \
  Feather/Utilities/FreeAccount/*.swift Feather/Utilities/CertificateReader/Models/CertificateModel.swift \
  Feather/Utilities/ZagContainers/ZagContainerRefresh.swift scripts/ZagLocalizationStub.swift \
  ZagContainers/Tools/HostRefreshTests.swift -o "$work/host-refresh"
"$work/host-refresh" "$@"
