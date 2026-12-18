#!/bin/sh
# Stops and removes both containers. Add --purge to also delete the database volume.
docker rm -f orderservice orderservice-db orderservice-db-proxy 2>/dev/null || true
if [ "$1" = "--purge" ]; then
  docker volume rm orderservice-db-data
fi
