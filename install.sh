#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
cd "$ROOT_DIR"
export PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin"
die() { echo "$*" >&2; exit 1; }
while IFS='=' read -r key value; do
    case "$key" in
        HOST_IP|HTTP_PORT|HTTPS_PORT|GATEWAY_GO_PORT|CORE_JAVA_PORT|POSTGRES_PORT|REDIS_PORT|DATA_ROOT|IMAGE_TAG|DAYS_TO_KEEP)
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
host_listener() {
    local address=$1 port=$2 listeners
    if command -v ss >/dev/null; then
        listeners=$(ss -H -ltnp "sport = :$port") || return 1
        awk -v ip="$address" -v port="$port" 'ip == "0.0.0.0" || $4 == ip ":" port || $4 ~ /^(0\.0\.0\.0|\*|\[::\]):/' <<< "$listeners"
    elif command -v lsof >/dev/null; then
        listeners=$(lsof -nP -iTCP:"$port" -sTCP:LISTEN) || [[ $? == 1 ]] || return 1
        awk -v ip="$address" -v port="$port" 'NR > 1 && (ip == "0.0.0.0" || $9 == ip ":" port || $9 == "*:" port) {print $1, "PID", $2, $9}' <<< "$listeners"
    else
        die 'Install ss or lsof to check host TCP listeners.'
    fi
}
check_ports() {
    local ids bindings='' key value address port owner listener migrate=''
    local HTTP_PORT=${HTTP_PORT:-80} HTTPS_PORT=${HTTPS_PORT:-443} GATEWAY_GO_PORT=${GATEWAY_GO_PORT:-8080}
    local POSTGRES_PORT=${POSTGRES_PORT:-5432} REDIS_PORT=${REDIS_PORT:-6379}
    ids=$(docker ps -q) || die 'Cannot list running containers'
    if [[ -n $ids ]]; then
        bindings=$(docker inspect -f '{{range $target, $bindings := .NetworkSettings.Ports}}{{range $bindings}}{{println $.Name $target .HostIp .HostPort}}{{end}}{{end}}' $ids) || die 'Cannot inspect published ports'
    fi
    for key in HTTP_PORT HTTPS_PORT GATEWAY_GO_PORT POSTGRES_PORT REDIS_PORT CORE_JAVA_PORT; do
        if [[ $key == CORE_JAVA_PORT ]]; then value=127.0.0.1:${CORE_JAVA_PORT:-18081}; else value=${!key}; fi
        address=0.0.0.0
        if [[ $value == *:* ]]; then address=${value%:*}; fi
        port=${value##*:}
        while true; do
            owner=$(awk -v ip="$address" -v port="$port" '
                $2 ~ /\/tcp$/ && $4 == port && (ip == "0.0.0.0" || $3 == ip || $3 == "0.0.0.0" || $3 == "::") {
                    owner = substr($1, 2)
                    if (owner !~ /^upself-/) exit
                }
                END {print owner}' <<< "$bindings")
            if [[ $owner == upself-* ]]; then break; fi
            if [[ -z $owner ]]; then
                listener=$(host_listener "$address" "$port") || die "Cannot check $key ($address:$port)"
                [[ -z $listener ]] || die "$key ($address:$port) is in use by $listener"
                break
            fi
            if [[ $key == CORE_JAVA_PORT && $port == 8081 ]] && grep -qx 'CORE_JAVA_PORT=8081' .env; then
                migrate=$owner
                port=18081
                continue
            fi
            die "$key ($address:$port) is in use by container $owner"
        done
    done
    if [[ -n $migrate ]]; then
        sed 's/^CORE_JAVA_PORT=8081$/CORE_JAVA_PORT=18081/' .env > .env.new && mv .env.new .env || die 'Cannot update .env'
        export CORE_JAVA_PORT=18081
        echo "Container $migrate uses 8081. Updated CORE_JAVA_PORT to 18081 in .env."
    fi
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
check_ports
compose up -d
compose exec -T upself-nginx nginx -t
compose exec -T upself-nginx nginx -s reload
wait_healthy upself-postgres upself-redis upself-core-java upself-gateway-go upself-nginx
if ! $skip_cron; then start_cron_backup add; fi
echo "User Portal http://$HOST_IP:$HTTP_PORT/"
echo "Admin Token Console http://$HOST_IP:$HTTP_PORT/admin.html"
echo "Admin Key (X-Admin-Key) $admin_hint"
echo "Gateway health http://$HOST_IP:$GATEWAY_GO_PORT/healthz"
