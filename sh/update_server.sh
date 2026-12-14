#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../install.sh"
service=${1#upself-}
case $service in
    postgres|redis|core-java|gateway-go|nginx) service=upself-$service ;;
    *) die 'Expected postgres, redis, core-java, gateway-go or nginx' ;;
esac
case ${2:-} in
    --pull) compose pull "$service" ;;
    '') ;;
    *) die 'Only --pull is supported' ;;
esac
compose up -d --no-deps --force-recreate "$service"
wait_healthy "$service"
