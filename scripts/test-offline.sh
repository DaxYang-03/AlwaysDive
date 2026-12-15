#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Keep the default run independent of local services, subprocess fixtures,
# the active clipboard, installed applications and the audio hardware.
skip='testAuditRegressionsLocalURLCloudflareAccountAndCancellation|testLocalASRProcessEnvironmentSanitizesDeadProxiesAndMapsExtras|testLoopbackProxyBypassAndOccupiedPortFallback|testPasteboardTransaction|testFactoryBuildsRealAndMockBridges|testHALObserverForMissingFixedDeviceCanStopAndRestartWithoutOpeningTheMic'
exec swift test --skip "($skip)" "$@"
