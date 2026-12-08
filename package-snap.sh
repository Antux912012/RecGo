#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILDER_IMAGE="${RECGO_SNAP_BUILDER:-localhost/ubuntu-snap-builder:latest}"

echo "==> Building RecGo Snap package in ${BUILDER_IMAGE}..."
podman run --rm --network=host \
    -v "${PROJECT_DIR}:/workspace" \
    -w /workspace \
    "${BUILDER_IMAGE}" \
    snapcraft pack --destructive-mode --verbosity=brief

SNAP_FILE="$(ls -1t "${PROJECT_DIR}"/rec-go_*.snap | head -n 1)"
if [[ -z "${SNAP_FILE}" || ! -f "${SNAP_FILE}" ]]; then
    echo "ERROR: No recgo_*.snap artifact found after snapcraft pack" >&2
    exit 1
fi

echo "==> Built: ${SNAP_FILE}"
echo "==> Verifying .snap squashfs contents..."
unsquashfs -cat "${SNAP_FILE}" meta/snap.yaml
echo "--- Key entries ---"
unsquashfs -l "${SNAP_FILE}" | grep -E 'meta/snap\.yaml|meta/gui/|usr/bin/recgo'
echo "==> Snap verification complete."
