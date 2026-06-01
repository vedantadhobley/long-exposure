#!/usr/bin/env bash
# dev-to-prod-copy.sh
#
# Copies the narrative-layer tables from long-exposure-dev-postgres to
# long-exposure-prod-postgres. The dev stack produces the data (Score +
# LLM stages); prod is the read-serving environment that the vedanta-systems
# unified API queries over the luv-prod docker network.
#
# What's copied (narrative-layer + bookkeeping):
#   narratives, interpretations, daily_synthesis, weekly_aggregate,
#   quarterly_aggregate, yearly_aggregate, selected_events, symbols,
#   pipeline_runs, validation_runs
#
# What's NOT copied:
#   - scored_events           (~10M rows; only needed for re-Score, which
#                              doesn't run on prod)
#   - wire-format hypertables (orders_*, trades, quotes, status_events, etc.;
#                              same reason — re-Score input, not read)
#   - order_lifecycle, daily_lifetime_by_symbol (re-Score derivations)
#   - daily_volume_by_symbol cagg (re-Score baseline)
#
# Idempotent. Re-running TRUNCATEs the target tables before reload, so
# state always matches the dev source at copy time. Schema is applied via
# schema.sql before reload (idempotent — every DDL is IF NOT EXISTS).
#
# Usage:
#   bash scripts/dev-to-prod-copy.sh
#
# Pre-conditions:
#   - long-exposure-dev-postgres up + has the dataset
#   - long-exposure-prod-postgres up
#   - schema.sql readable at parser/src/main/resources/schema.sql

set -euo pipefail

DEV_PG="long-exposure-dev-postgres"
PROD_PG="long-exposure-prod-postgres"
DB="longexposure"
USER="leuser"
SCHEMA_FILE="parser/src/main/resources/schema.sql"
DUMP_FILE="/tmp/le-narratives-dump-$(printf '%(%s)T' -1).sql"

NARRATIVE_TABLES=(
  narratives
  interpretations
  daily_synthesis
  weekly_aggregate
  quarterly_aggregate
  yearly_aggregate
  selected_events
  symbols
  pipeline_runs
  validation_runs
)

echo "===== preflight ====="
for c in "$DEV_PG" "$PROD_PG"; do
  if ! docker ps --format '{{.Names}}' | grep -q "^${c}$"; then
    echo "ERROR: container $c not running" >&2
    exit 1
  fi
done
if [[ ! -f "$SCHEMA_FILE" ]]; then
  echo "ERROR: $SCHEMA_FILE not found — run from repo root" >&2
  exit 1
fi
echo "  dev:  $DEV_PG    OK"
echo "  prod: $PROD_PG   OK"
echo "  schema.sql       OK"

echo
echo "===== source row counts (dev) ====="
docker exec "$DEV_PG" psql -U "$USER" -d "$DB" -t -A -F$'\t' -c "
  $(printf 'SELECT %s, COUNT(*) FROM %s\nUNION ALL\n' "$(printf "'%s'" "${NARRATIVE_TABLES[0]}")" "${NARRATIVE_TABLES[0]}")
  $(for t in "${NARRATIVE_TABLES[@]:1}"; do
      printf "SELECT '%s', COUNT(*) FROM %s\nUNION ALL\n" "$t" "$t"
    done | sed '$ s/UNION ALL$//')
" | awk -F'\t' '{ printf "  %-22s %s\n", $1, $2 }'

echo
echo "===== apply schema on prod (idempotent) ====="
docker exec -i "$PROD_PG" psql -U "$USER" -d "$DB" --quiet --no-psqlrc < "$SCHEMA_FILE" > /dev/null
echo "  schema applied"

echo
echo "===== TRUNCATE narrative tables on prod (idempotent reload) ====="
TRUNCATE_LIST=$(IFS=,; echo "${NARRATIVE_TABLES[*]}")
docker exec "$PROD_PG" psql -U "$USER" -d "$DB" --quiet --no-psqlrc -c \
  "TRUNCATE ${TRUNCATE_LIST} RESTART IDENTITY CASCADE;"
echo "  truncated"

echo
echo "===== dump narrative tables from dev → ${DUMP_FILE} ====="
DUMP_ARGS=()
for t in "${NARRATIVE_TABLES[@]}"; do
  DUMP_ARGS+=("--table=public.$t")
done
docker exec "$DEV_PG" pg_dump -U "$USER" -d "$DB" \
  --data-only --no-owner --no-acl \
  "${DUMP_ARGS[@]}" > "$DUMP_FILE"
DUMP_SIZE=$(du -h "$DUMP_FILE" | awk '{print $1}')
echo "  dumped ($DUMP_SIZE)"

echo
echo "===== restore to prod ====="
docker exec -i "$PROD_PG" psql -U "$USER" -d "$DB" --quiet --no-psqlrc \
  --set ON_ERROR_STOP=on < "$DUMP_FILE" > /dev/null
echo "  restored"

echo
echo "===== verify (prod row counts) ====="
docker exec "$PROD_PG" psql -U "$USER" -d "$DB" -t -A -F$'\t' -c "
  $(for i in "${!NARRATIVE_TABLES[@]}"; do
      t="${NARRATIVE_TABLES[$i]}"
      if [[ $i -eq 0 ]]; then
        printf "SELECT '%s', COUNT(*) FROM %s\n" "$t" "$t"
      else
        printf "UNION ALL\nSELECT '%s', COUNT(*) FROM %s\n" "$t" "$t"
      fi
    done)
" | awk -F'\t' '{ printf "  %-22s %s\n", $1, $2 }'

echo
echo "===== verifier-passed snapshot ====="
docker exec "$PROD_PG" psql -U "$USER" -d "$DB" -t -A -F$'\t' -c "
  SELECT 'narratives passed', COUNT(*) FROM narratives WHERE verifier_passed
  UNION ALL
  SELECT 'interpretations passed', COUNT(*) FROM interpretations WHERE verifier_passed
  UNION ALL
  SELECT 'daily_synthesis passed', COUNT(*) FROM daily_synthesis WHERE verifier_passed
  UNION ALL
  SELECT 'weekly_aggregate passed', COUNT(*) FROM weekly_aggregate WHERE verifier_passed;
" | awk -F'\t' '{ printf "  %-30s %s\n", $1, $2 }'

# Keep dump for forensics if anything looks off; otherwise rm:
echo
echo "  Dump kept at $DUMP_FILE (delete when satisfied)"
echo
echo "DONE."
