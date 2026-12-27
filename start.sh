#!/bin/sh
set -u

export PATH="/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin:${PATH:-}"

DATA_DIR="/tmp/omniroute-data"
BACKUP_DIR="/tmp/backup"
APP_PORT="${PORT:-20128}"

DB="$DATA_DIR/storage.sqlite"

export HOST="0.0.0.0"
export PORT="$APP_PORT"
export DATA_DIR="$DATA_DIR"

mkdir -p "$DATA_DIR"

echo "=== RUNTIME START ==="

OMNIROUTE_BIN="$(command -v omniroute || true)"

if [ -z "$OMNIROUTE_BIN" ] && [ -x "/usr/local/bin/omniroute" ]; then
  OMNIROUTE_BIN="/usr/local/bin/omniroute"
fi

if [ -z "$OMNIROUTE_BIN" ]; then
  echo "ERROR: OmniRoute not found."
  exit 127
fi

echo "[Startup] OmniRoute: $OMNIROUTE_BIN"

# ==========================================
# RESTORE FROM GITHUB
# ==========================================

if [ -n "${GITHUB_TOKEN:-}" ] &&
   [ -n "${GITHUB_USER:-}" ] &&
   [ -n "${BACKUP_REPO_NAME:-}" ]; then

  REPO_URL="https://${GITHUB_TOKEN}@github.com/${GITHUB_USER}/${BACKUP_REPO_NAME}.git"

  rm -rf "$BACKUP_DIR"

  if git clone --depth 1 "$REPO_URL" "$BACKUP_DIR"; then

    echo "[Backup] Repository connected."

    if [ ! -s "$DB" ] && [ -s "$BACKUP_DIR/storage.sqlite" ]; then
      cp "$BACKUP_DIR/storage.sqlite" "$DB"
      echo "[Backup] Database restored from GitHub."
    elif [ -s "$DB" ]; then
      echo "[Backup] Local database preserved."
    fi

  else
    echo "[Backup] WARNING: GitHub clone failed."
  fi

else
  echo "[Backup] GitHub credentials missing."
fi

# ==========================================
# SQLITE REPAIR BEFORE STARTUP
# ==========================================

if [ -s "$DB" ] && command -v sqlite3 >/dev/null 2>&1; then

  echo "[Repair] Checking database..."

  INDEX_EXISTS="$(sqlite3 "$DB" \
    "SELECT count(*) FROM sqlite_master WHERE type='index' AND name='idx_jr_job_id';" 2>/dev/null || echo 0)"

  if [ "$INDEX_EXISTS" = "1" ]; then

    echo "[Repair] Found idx_jr_job_id."

    PRE_REPAIR="$DATA_DIR/storage.sqlite.pre-repair"

    rm -f "$PRE_REPAIR"

    if sqlite3 "$DB" ".backup '$PRE_REPAIR'" &&
       [ -s "$PRE_REPAIR" ]; then

      echo "[Repair] Safety copy created."

      if sqlite3 "$DB" "REINDEX idx_jr_job_id;"; then

        CHECK="$(sqlite3 "$DB" "PRAGMA integrity_check;" 2>&1)"
        STATUS=$?

        if [ "$STATUS" -eq 0 ] && [ "$CHECK" = "ok" ]; then
          echo "[Repair] SUCCESS: Database integrity verified."
          rm -f "$PRE_REPAIR"
        else
          echo "[Repair] ERROR: Integrity check failed after REINDEX."
          echo "$CHECK"

          rm -f "$DB-wal" "$DB-shm"
          cp "$PRE_REPAIR" "$DB"

          echo "[Repair] Original database restored."
          echo "[Repair] Stopping startup to protect data."
          exit 1
        fi

      else
        echo "[Repair] ERROR: REINDEX failed."

        rm -f "$DB-wal" "$DB-shm"
        cp "$PRE_REPAIR" "$DB"

        echo "[Repair] Original database restored."
        exit 1
      fi

    else
      echo "[Repair] ERROR: Could not create safety copy."
      echo "[Repair] Refusing to modify database."
      exit 1
    fi

  else
    echo "[Repair] Target index not found."
    echo "[Repair] Checking general database integrity..."

    CHECK="$(sqlite3 "$DB" "PRAGMA integrity_check;" 2>&1)"
    STATUS=$?

    if [ "$STATUS" -ne 0 ] || [ "$CHECK" != "ok" ]; then
      echo "[Repair] Database integrity problem:"
      echo "$CHECK"
      exit 1
    fi
  fi

else
  echo "[Repair] Database or sqlite3 unavailable."
fi

# ==========================================
# AUTOMATIC GITHUB BACKUP
# ==========================================

if [ -d "$BACKUP_DIR/.git" ] &&
   command -v sqlite3 >/dev/null 2>&1; then

  (
    cd "$BACKUP_DIR" || exit 1

    git config user.email "backup@omniroute.local"
    git config user.name "OmniRoute Backup"

    echo "[Backup] Automatic backup started: 60 seconds."

    while true; do
      sleep 60

      [ -s "$DB" ] || continue

      TEMP_BACKUP="$BACKUP_DIR/storage.sqlite.tmp"

      rm -f "$TEMP_BACKUP"

      if sqlite3 "$DB" ".backup '$TEMP_BACKUP'"; then

        CHECK="$(sqlite3 "$TEMP_BACKUP" "PRAGMA integrity_check;" 2>&1)"
        STATUS=$?

        if [ "$STATUS" -eq 0 ] &&
           [ "$CHECK" = "ok" ] &&
           [ -s "$TEMP_BACKUP" ]; then

          mv "$TEMP_BACKUP" "$BACKUP_DIR/storage.sqlite"

          if [ -n "$(git status --porcelain -- storage.sqlite)" ]; then

            git add storage.sqlite

            git commit -m "Auto-backup $(date -u +%Y-%m-%dT%H:%M:%SZ)" \
              >/dev/null 2>&1 || true

          fi

          if git push origin HEAD >/dev/null 2>&1; then
            echo "[Backup] SUCCESS: GitHub synchronized."
          else
            echo "[Backup] ERROR: GitHub push failed."
          fi

        else
          echo "[Backup] WARNING: Integrity check failed."
          echo "$CHECK"
          echo "[Backup] Previous backup preserved."
          rm -f "$TEMP_BACKUP"
        fi

      else
        echo "[Backup] ERROR: SQLite backup failed."
        rm -f "$TEMP_BACKUP"
      fi

    done

  ) &

else
  echo "[Backup] Automatic backup unavailable."
fi

# ==========================================
# START OMNIROUTE
# ==========================================

echo "[Startup] Starting OmniRoute on $HOST:$PORT..."

exec "$OMNIROUTE_BIN"
