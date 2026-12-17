#!/usr/bin/env sh
set -eu

IMAGE_NAME="orderservice"
CONTAINER_NAME="orderservice"
ENV_FILE="debug.env"

if [ ! -f "$ENV_FILE" ]; then
  echo "Error: $ENV_FILE not found in $(pwd)" >&2
  exit 1
fi

echo "Building Docker image '$IMAGE_NAME'..."
docker build -t "$IMAGE_NAME" .

if docker ps -a --format '{{.Names}}' | grep -q "^${CONTAINER_NAME}\$"; then
  echo "Removing existing container '$CONTAINER_NAME'..."
  docker rm -f "$CONTAINER_NAME" >/dev/null
fi

echo "Starting container '$CONTAINER_NAME'..."
docker run -d \
  --name "$CONTAINER_NAME" \
  --env-file "$ENV_FILE" \
  --network host \
  "$IMAGE_NAME" >/dev/null

echo "Container '$CONTAINER_NAME' is running. Recent logs:"
docker logs --tail 20 "$CONTAINER_NAME"