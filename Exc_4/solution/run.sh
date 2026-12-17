#!/bin/sh
# Builds the orderservice image and starts PostgreSQL + orderservice as containers.
# Both containers use the host network, so the service reaches the db via DB_HOST=127.0.0.1.
set -e
cd "$(dirname "$0")"

ENV_FILE=debug.env
DB_CONTAINER=orderservice-db
APP_CONTAINER=orderservice
DB_VOLUME=orderservice-db-data

# docker build
docker build -t orderservice .

# remove old containers (volume is kept, so data persists)
docker rm -f "$APP_CONTAINER" "$DB_CONTAINER" 2>/dev/null || true

# docker run db
docker volume create "$DB_VOLUME" >/dev/null
docker run -d \
  --name "$DB_CONTAINER" \
  --network host \
  --env-file "$ENV_FILE" \
  -v "$DB_VOLUME":/var/lib/postgresql/18/docker \
  postgres:18

# wait until postgres accepts connections
echo "Waiting for database..."
until docker exec "$DB_CONTAINER" sh -c 'pg_isready -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -p "$PGPORT"'; do
  sleep 1
done

# docker run orderservice
docker run -d \
  --name "$APP_CONTAINER" \
  --network host \
  --env-file "$ENV_FILE" \
  orderservice

echo "Orderservice running on http://localhost:3000 (OpenAPI: http://localhost:3000/openapi/index.html)"
