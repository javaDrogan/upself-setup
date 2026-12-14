#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../install.sh"
mkdir -p base_support server_support
archive_image() {
    local archive="$1/${2//\//-}.tar.gz"
    archive=${archive//:/-}
    docker save "$2" | gzip > "$archive.part"
    gzip -t "$archive.part"
    mv "$archive.part" "$archive"
    echo "Exported $archive"
}
if [[ -f ../upself-server/scripts/build-images.sh ]]; then build_images; fi
for app in "${apps[@]}"; do
    image=upself/$app:$IMAGE_TAG
    docker image inspect "$image" >/dev/null 2>&1 || docker pull "$image"
    archive_image server_support "$image"
done
for image in postgres:16-alpine redis:7-alpine alpine/openssl:latest; do
    docker pull "$image"
    archive_image base_support "$image"
done
