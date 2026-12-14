#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
cd "$ROOT_DIR"
export PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
die() { echo "$*" >&2; exit 1; }
while IFS='=' read -r key value; do
    case "$key" in
        HOST_IP|HTTP_PORT|HTTPS_PORT|GATEWAY_GO_PORT|DATA_ROOT|IMAGE_TAG|DAYS_TO_KEEP)
            export "$key=${!key:-$value}" ;;
    esac
done < .env
apps=(core-java gateway-go web-nginx)
compose() {
    if command -v docker-compose >/dev/null; then docker-compose "$@"; else docker compose "$@"; fi
}
ask() {
    local answer=''
    if ! $yes_mode; then read -r -p "$1 [$2] " answer || exit 1; fi
    printf '%s\n' "${answer:-$2}"
}
start_cron_backup() {
    local current filtered job
    command -v crontab >/dev/null || { echo 'crontab unavailable, skipping scheduled backup' >&2; return; }
    if ! current=$(LC_ALL=C crontab -l 2>&1); then
        case "$current" in *'no crontab for'*) current='' ;; *) die "$current" ;; esac
    fi
    printf -v job '0 */12 * * * %q >/dev/null 2>&1' "$ROOT_DIR/sh/backup_db.sh"
    filtered=$(printf '%s\n' "$current" | JOB="$job" awk '$0 != ENVIRON["JOB"]')
    if [[ $1 == add ]]; then filtered="${filtered:+$filtered$'\n'}$job"; fi
    if [[ $current != "$filtered" ]]; then printf '%s\n' "$filtered" | crontab -; fi
}
build_images() {
    [[ -f ../upself-server/scripts/build-images.sh ]] || die 'Missing ../upself-server/scripts/build-images.sh'
    (cd ../upself-server && bash scripts/build-images.sh)
}
load_or_build_images() {
    local archive app missing=false
    for archive in base_support/*.tar.gz server_support/*.tar.gz; do
        if [[ -f $archive ]]; then docker load -i "$archive"; fi
    done
    for app in "${apps[@]}"; do
        docker image inspect "upself/$app:$IMAGE_TAG" >/dev/null 2>&1 || missing=true
    done
    if $build || { $missing && [[ -f ../upself-server/scripts/build-images.sh ]]; }; then
        build_images
        for app in "${apps[@]}"; do docker image inspect "upself/$app:$IMAGE_TAG" >/dev/null; done
    fi
}
detect_ip() {
    if [[ $HOST_IP != 127.0.0.1 ]]; then echo "$HOST_IP"
    elif [[ $os == Darwin ]]; then ipconfig getifaddr en0 2>/dev/null || true
    else hostname -I 2>/dev/null | awk '{print $1}' || true; fi
}
deploy_config() {
    local detected host cert=nginx/certs/private
    local file default_key=upself_admin_2026
    for file in env/core-java.env env/gateway-go.env; do
        if grep -q '^UPSELF_ADMIN_KEY=$' "$file"; then
            sed "s/^UPSELF_ADMIN_KEY=$/UPSELF_ADMIN_KEY=$default_key/" "$file" > "$file.new"
            mv "$file.new" "$file"
        elif ! grep -q '^UPSELF_ADMIN_KEY=' "$file"; then
            printf '\nUPSELF_ADMIN_KEY=%s\n' "$default_key" >> "$file"
        fi
    done
    admin_hint='custom key configured in env/gateway-go.env'
    if grep -Fxq "UPSELF_ADMIN_KEY=$default_key" env/gateway-go.env; then
        admin_hint="$default_key (public default, rotate before deployment)"
    fi
    detected=$(detect_ip)
    host=${override:-$(ask 'Host IPv4' "${detected:-127.0.0.1}")}
    [[ $host =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && awk -F. '{for(i=1;i<=4;i++) if($i>255) exit 1}' <<< "$host" || die 'Invalid IPv4 address'
    export HOST_IP=$host
    sed "s/^HOST_IP=.*/HOST_IP=$host/" .env > .env.new && mv .env.new .env
    mkdir -p "$DATA_ROOT"/{postgres,redis,backup,logs/{nginx,gateway-go,core-java}} nginx/certs openssl/certs
    chmod 755 install.sh uninstall.sh sh/*.sh openssl/scripts/*.sh
    chmod 644 nginx/nginx.conf nginx/scripts/*.conf redis/conf/*.conf postgres/db/*.sql
    chmod 600 env/*.env
    if [[ ! -s $cert.crt && ! -s $cert.key ]]; then
        if command -v openssl >/dev/null; then
            sh openssl/scripts/generate_ssl_tmp.sh nginx/certs
        else
            compose -f docker-compose-openssl.yml run --rm openssl
            cp openssl/certs/private.{key,crt} nginx/certs/
        fi
    fi
    [[ -s $cert.crt && -s $cert.key ]] || die 'Incomplete TLS key pair'
    chmod 600 "$cert.key"
    chmod 644 "$cert.crt"
    sed "s/\${HOST_IP}/$HOST_IP/g" nginx/scripts/upself_tmp.conf > nginx/conf/upself.conf
    chmod 644 nginx/conf/upself.conf
}
wait_healthy() {
    local deadline=$((SECONDS + 300)) service state ready
    while (( SECONDS < deadline )); do
        ready=true
        for service in "$@"; do
            state=$(docker inspect -f '{{.State.Health.Status}}' "$service")
            if [[ $state != healthy ]]; then ready=false; break; fi
        done
        if $ready; then compose ps; return; fi
        sleep 3
    done
    compose ps
    die "Health timeout for $service ($state). Check compose logs."
}
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0
yes_mode=false skip_cron=false build=false override=${HOST_IP_OVERRIDE:-}
while (( $# )); do
    case $1 in
        -y|--yes) yes_mode=true ;;
        --skip-cron) skip_cron=true ;;
        --build-from-source) build=true ;;
        --host-ip) override=${2:?missing IP}; shift ;;
        *) die "Unknown option $1" ;;
    esac
    shift
done
os=$(uname -s)
case $os in
    Linux) if (( EUID != 0 )); then echo 'Docker socket access and writable data directories required'; fi ;;
    Darwin) echo 'Using Docker Desktop' ;;
    *) die "Unsupported OS $os" ;;
esac
echo "Local clock $(date '+%F %T %Z %z')"
case $(ask 'Continue with this time?' yes) in y|Y|yes|YES) ;; *) exit 1 ;; esac
command -v docker >/dev/null || die 'Install Docker first'
docker info >/dev/null || die 'Check Docker daemon and permissions'
compose version
if [[ $os == Linux ]]; then setenforce 0 2>/dev/null || true; fi
load_or_build_images
deploy_config
compose up -d
compose exec -T upself-nginx nginx -t
compose exec -T upself-nginx nginx -s reload
wait_healthy upself-postgres upself-redis upself-core-java upself-gateway-go upself-nginx
if ! $skip_cron; then start_cron_backup add; fi
echo "User Portal http://$HOST_IP:$HTTP_PORT/"
echo "Admin Token Console http://$HOST_IP:$HTTP_PORT/admin.html"
echo "Admin Key (X-Admin-Key) $admin_hint"
echo "Gateway health http://$HOST_IP:$GATEWAY_GO_PORT/healthz"
