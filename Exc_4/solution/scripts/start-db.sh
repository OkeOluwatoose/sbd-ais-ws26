#!/usr/bin/env sh
set -eu

VOLUME_NAME="ordersystem_pgdata"
CONTAINER_NAME="ordersystem-db"
ENV_FILE="debug.env"
PG_DATA_DIR="/var/lib/postgresql/18/docker"

if [ ! -f "$ENV_FILE" ]; then
  echo "Error: $ENV_FILE not found in $(pwd)" >&2
  exit 1
fi

docker volume create "$VOLUME_NAME" >/dev/null

if docker ps -a --format '{{.Names}}' | grep -q "^${CONTAINER_NAME}\$"; then
  if ! docker ps --format '{{.Names}}' | grep -q "^${CONTAINER_NAME}\$"; then
    echo "Starting existing container '$CONTAINER_NAME'..."
    docker start "$CONTAINER_NAME" >/dev/null
  else
    echo "Container '$CONTAINER_NAME' is already running."
  fi
else
  echo "Creating and starting '$CONTAINER_NAME'..."
  docker run -d \
    --name "$CONTAINER_NAME" \
    --env-file "$ENV_FILE" \
    --network host \
    -v "${VOLUME_NAME}:${PG_DATA_DIR}" \
    postgres:18 >/dev/null
fi

echo "Waiting for PostgreSQL to accept connections..."
until docker exec "$CONTAINER_NAME" pg_isready -U docker -d order >/dev/null 2>&1; do
  sleep 1
done

echo "PostgreSQL is ready on 127.0.0.1:5432."