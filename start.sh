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
  echo "[Startup] ERROR: OmniRoute not found."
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
    else
      echo "[Backup] No previous database found."
    fi

  else
    echo "[Backup] WARNING: GitHub clone failed."
  fi
else
  echo "[Backup] GitHub credentials missing."
fi

# ==========================================
# REBUILD ALL SQLITE INDEXES
# ==========================================

if [ -s "$DB" ]; then

  if ! command -v sqlite3 >/dev/null 2>&1; then
    echo "[Repair] ERROR: sqlite3 unavailable."
    exit 1
  fi

  echo "[Repair] Creating safety copy..."

  PRE_REPAIR="$DATA_DIR/storage.sqlite.pre-repair"

  rm -f "$PRE_REPAIR"

  if ! sqlite3 "$DB" ".backup '$PRE_REPAIR'" ||
     [ ! -s "$PRE_REPAIR" ]; then
    echo "[Repair] ERROR: Safety copy failed."
    exit 1
  fi

  echo "[Repair] Safety copy created."

  echo "[Repair] Rebuilding ALL database indexes..."

  if sqlite3 "$DB" "REINDEX;"; then

    echo "[Repair] Index rebuilding completed."

    CHECK="$(sqlite3 "$DB" "PRAGMA integrity_check;" 2>&1)"
    STATUS=$?

    if [ "$STATUS" -eq 0 ] && [ "$CHECK" = "ok" ]; then

      echo "[Repair] SUCCESS: Database integrity verified."

      rm -f "$PRE_REPAIR"

    else

      echo "[Repair] ERROR: Integrity check failed."
      echo "$CHECK"

      echo "[Repair] Restoring original database..."

      rm -f "$DB-wal" "$DB-shm"

      if cp "$PRE_REPAIR" "$DB"; then
        echo "[Repair] Original database restored."
      else
        echo "[Repair] CRITICAL: Restoration failed."
      fi

      exit 1
    fi

  else

    echo "[Repair] ERROR: REINDEX failed."

    rm -f "$DB-wal" "$DB-shm"

    if cp "$PRE_REPAIR" "$DB"; then
      echo "[Repair] Original database restored."
    else
      echo "[Repair] CRITICAL: Restoration failed."
    fi

    exit 1
  fi

else
  echo "[Repair] No existing database to repair."
fi

# ==========================================
# AUTOMATIC GITHUB BACKUP EVERY 60 SECONDS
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
            echo "[Backup] ERROR: GitHub push failed. Will retry."
          fi

        else

          echo "[Backup] WARNING: Integrity check failed."
          echo "[Backup] SQLite reported: $CHECK"
          echo "[Backup] Previous valid backup preserved."

          rm -f "$TEMP_BACKUP"
        fi

      else

        echo "[Backup] ERROR: SQLite backup operation failed."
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
