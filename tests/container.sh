#!/bin/bash
# Set up and use a clean system in a container, as CI does. Needs Docker.
#   tests/container.sh ubuntu:24.04 mysql
# The project is copied in, and the container is removed at the end.
set -euo pipefail
cd "$(dirname "$0")/.."
image=${1:?image, such as ubuntu:24.04} db=${2:?database: mysql or mariadb}

# Registries limit downloads by address, and CI shares its addresses.
pull() {
    local try from
    for try in 1 2 3; do
        for from in public.ecr.aws/docker/library mirror.gcr.io/library docker.io/library; do
            if docker pull -q "$from/$image"; then image="$from/$image"; return 0; fi
        done
        echo "No registry has $image for us now; attempt $try of 3" >&2
        [ "$try" -eq 3 ] || sleep $((try * 30))
    done
    return 1
}
pull

# --init clears finished processes, which the MySQL installer waits for.
box=$(docker run -d --init "$image" sleep infinity)
trap 'docker rm -f "$box" > /dev/null' EXIT
docker cp -q . "$box:/site-manager"
inside() { docker exec -w /site-manager "$box" "$@"; }

if ! { inside bash site-manager.sh setup --yes --env server --php 8.4 --db "$db" --node 24 --no-firewall && inside bash tests/smoke.sh; }; then
    echo "===== the end of the log"
    inside tail -n 300 /var/log/site-manager/site-manager.log || true
    exit 1
fi
