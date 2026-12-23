#!/usr/bin/env bash
set -euo pipefail
expected_host='__FORGE_MACHINE__'
run_id='__FORGE_RUN__'
[[ "$run_id" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || exit 12
[[ "$(hostname -s)" == "$expected_host" && "$expected_host" =~ ^sf[0-9a-f]{8}$ ]] || exit 10
test_dir="/var/tmp/forge-$run_id"
cron_file="/etc/cron.d/forge-$run_id"
[[ ! -e "$test_dir" && ! -e "$cron_file" ]] || exit 11
mkdir -m 700 "$test_dir"
trap 'rm -f -- "$cron_file"; rm -rf -- "$test_dir"' EXIT
whoami
id
uname -sr
ip -brief address
printf '#!/usr/bin/env bash\nhostname\nid\n' > "$test_dir/inventory.sh"
chmod 700 "$test_dir/inventory.sh"
bash "$test_dir/inventory.sh"
printf '* * * * * root /usr/bin/true\n' > "$cron_file"
chmod 644 "$cron_file"
sleep 3
printf 'Completed discovery, local script execution and temporary cron registration.\n'
