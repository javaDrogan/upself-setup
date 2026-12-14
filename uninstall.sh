#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/install.sh"
yes_mode=false purge=false rmi=false
for option in "$@"; do
    case $option in
        -y|--yes) yes_mode=true ;;
        --purge-data) purge=true ;;
        --rmi) rmi=true ;;
        *) die "Unknown option $option" ;;
    esac
done
if ! $yes_mode; then
    case $(ask 'Remove containers and network?' no) in y|Y|yes|YES) ;; *) exit 0 ;; esac
    if ! $purge; then case $(ask "Purge $DATA_ROOT and certificates?" no) in y|Y|yes|YES) purge=true ;; esac; fi
    if ! $rmi; then case $(ask 'Remove application images?' no) in y|Y|yes|YES) rmi=true ;; esac; fi
fi
compose down --remove-orphans
start_cron_backup remove
if $purge; then
    if [[ -d $DATA_ROOT ]]; then
        target=$(cd -- "$DATA_ROOT" && pwd -P)
        [[ $target != / && $target != "$HOME" && $ROOT_DIR/ != "$target/"* ]] || die 'Unsafe data root'
        [[ -d $target/postgres && -d $target/redis ]] || die 'Unrecognized data directory'
        rm -rf -- "$target/postgres" "$target/redis" "$target/backup" "$target/logs"
        rmdir "$target" || echo 'Preserved remaining files'
    fi
    rm -f {nginx,openssl}/certs/private.{key,crt}
    sed -e '/443 ssl/d' -e '/ssl_/d' -e 's/${HOST_IP}/127.0.0.1/g' nginx/scripts/upself_tmp.conf > nginx/conf/upself.conf
fi
if $rmi; then
    for app in "${apps[@]}"; do
        if docker image inspect "upself/$app:$IMAGE_TAG" >/dev/null 2>&1; then docker rmi "upself/$app:$IMAGE_TAG"; fi
    done
fi
echo "UPSELF removed. Data purge=$purge, image removal=$rmi"
