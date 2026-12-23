#!/usr/bin/env bash
set -euo pipefail
expected_host='__FORGE_MACHINE__'
run_id='__FORGE_RUN__'
[[ "$run_id" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || exit 12
[[ "$(hostname -s)" == "$expected_host" && "$expected_host" =~ ^sf[0-9a-f]{8}$ ]] || exit 10
test_dir="/var/tmp/forge-$run_id"
[[ ! -e "$test_dir" ]] || exit 11
mkdir -m 700 "$test_dir"
trap 'rm -rf -- "$test_dir"' EXIT
mkdir "$test_dir/documents"
for number in $(seq 1 50); do
    printf 'Test document %s for %s\n' "$number" "$run_id" > "$test_dir/documents/document-$number.txt"
done
find "$test_dir/documents" -type f -print
cat "$test_dir"/documents/*.txt > "$test_dir/collected.txt"
tar -czf "$test_dir/staged.tar.gz" -C "$test_dir" documents collected.txt
tar -tzf "$test_dir/staged.tar.gz" > /dev/null
printf 'Completed collection and archive staging of 50 dummy documents.\n'
