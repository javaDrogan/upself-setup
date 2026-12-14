#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../install.sh"
umask 077
days=${DAYS_TO_KEEP:-7}
[[ $days =~ ^[1-9][0-9]*$ ]] || die 'DAYS_TO_KEEP must be a positive integer'
directory=$DATA_ROOT/backup
mkdir -p "$directory"
output="$directory/upself_$(date +%Y%m%d_%H%M%S)_$$.sql.gz"
trap 'rm -f "$output.part"' EXIT
docker exec upself-postgres sh -ec 'exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' | gzip > "$output.part"
gzip -t "$output.part"
mv "$output.part" "$output"
find "$directory" -type f -name 'upself_*.sql.gz' -mtime +"$((days - 1))" -delete
echo "Backup saved to $output"
