#!/bin/bash
set -euo pipefail
image=${1:?image required}
# Includes SSH/key delivery, non-root execution, timeout receipts and rejection
# of software Vulkan. Actual NVIDIA/UE acceptance remains a separate pod gate.
bash ci-smoke.sh "$image"
docker run --rm --network none --user tester --workdir /tmp "$image" python3 /opt/vibecopter/build_probe.py
docker run --rm "$image" bash -c '
  test "$LINUX_MULTIARCH_ROOT" = /opt/ef-build/sdk/v22_clang-16.0.6-centos7
  test ! -e /opt/ef-build/engine
  test ! -e /workspace/ue543-bootstrap/source
  command -v pigz && command -v vulkaninfo && command -v git-lfs
  dpkg-query -W libicu-dev libasound2 libwayland-server0
  cat /opt/ef-build/image.json
'
