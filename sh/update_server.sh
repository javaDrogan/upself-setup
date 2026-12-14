#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../install.sh"
usage='Usage: update_server.sh <postgres|redis|core-java|gateway-go|nginx|all> [--pull|--build]'
(( $# >= 1 && $# <= 2 )) || die "$usage"
service=${1#upself-}
case $service in
    postgres|redis|core-java|gateway-go|nginx) services=("upself-$service") ;;
    all) services=(upself-core-java upself-gateway-go upself-nginx) ;;
    *) die "$usage" ;;
esac
case ${2:-} in
    --pull) compose pull "${services[@]}" ;;
    --build) build_images ;;
    '') ;;
    *) die "$usage" ;;
esac
compose up -d --no-deps --force-recreate "${services[@]}"
wait_healthy "${services[@]}"
