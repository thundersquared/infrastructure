#!/bin/sh
# Monit program check: verify all containers in a Docker Compose stack are running.
# Managed by Ansible (system/monit role).
#
# Usage: check-docker-stack.sh <stack-directory>
# Exit 0 = all stack containers running (or no containers expected yet).
# Exit 1 = one or more containers are stopped/exited/dead/paused.
#
# Monit runs this at each cycle. A non-zero exit for N consecutive cycles
# triggers the configured alert and exec action.

set -eu

STACK_DIR="${1:-}"
if [ -z "$STACK_DIR" ]; then
  echo "usage: check-docker-stack.sh <stack-directory>" >&2
  exit 2
fi

if [ ! -d "$STACK_DIR" ]; then
  echo "stack directory not found: $STACK_DIR" >&2
  exit 2
fi

cd "$STACK_DIR"

if [ ! -f "docker-compose.yml" ] && [ ! -f "docker-compose.yaml" ] && [ ! -f "compose.yml" ]; then
  echo "no compose file in: $STACK_DIR" >&2
  exit 2
fi

# One call per check: monit runs this for every stack at each cycle.
CONTAINERS=$(/usr/bin/docker compose ps \
  --all \
  --format '{{.Name}} {{.State}}' \
  2>/dev/null || true)

STOPPED=""
RUNNING=0
TOTAL=0
# A here-document, not a pipe, so that the variables survive the loop.
while read -r NAME STATE; do
  [ -n "$NAME" ] || continue
  TOTAL=$((TOTAL + 1))
  case "$STATE" in
    running)
      RUNNING=$((RUNNING + 1))
      ;;
    exited | dead | paused | restarting)
      STOPPED="${STOPPED:+$STOPPED
}$NAME"
      ;;
  esac
done <<EOT
$CONTAINERS
EOT

if [ -n "$STOPPED" ]; then
  # Print stopped container names for monit's program output / alerts.
  echo "stopped containers in $STACK_DIR: $STOPPED"
  exit 1
fi

# Also verify at least one container is running (catches containers that were
# created but never started, which would show zero exited containers).
if [ "$TOTAL" -gt 0 ] && [ "$RUNNING" -eq 0 ]; then
  echo "no running containers in $STACK_DIR (total expected: $TOTAL)"
  exit 1
fi

exit 0
