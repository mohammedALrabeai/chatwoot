#!/bin/sh

set -x

# Remove a potentially pre-existing server.pid for Rails.
rm -rf /app/tmp/pids/server.pid
rm -rf /app/tmp/cache/*

echo "Waiting for postgres to become ready...."

# Let DATABASE_URL env take presedence over individual connection params.
# This is done to avoid printing the DATABASE_URL in the logs
$(docker/entrypoints/helpers/pg_database_url.rb)
PG_READY="pg_isready -h $POSTGRES_HOST -p $POSTGRES_PORT -U $POSTGRES_USERNAME"

until $PG_READY
do
  sleep 2;
done

echo "Database ready to accept connections."

# Gems are baked into the production image at build time. Running `bundle install` on EVERY
# boot added ~15-30s to startup, which made the health watchdog treat a cold-booting rails as
# unhealthy and restart it mid-boot -> recreate loop -> prolonged outages (2026-10-10, 2026-10-17).
# Only install when gems are actually missing (e.g. local dev with mounted code); in production
# `bundle check` passes and we skip straight to boot.
if ! bundle check > /dev/null 2>&1; then
  echo "Gems missing from bundle — installing..."
  bundle install
fi

# Execute the main process of the container
exec "$@"
