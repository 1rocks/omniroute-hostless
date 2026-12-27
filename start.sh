#!/bin/sh
set -u

export PATH="/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin:${PATH:-}"

DATA_DIR="/tmp/omniroute-data"
BACKUP_DIR="/tmp/backup"
APP_PORT="${PORT:-20128}"

export HOST="0.0.0.0"
export PORT="$APP_PORT"
export DATA_DIR="$DATA_DIR"

mkdir -p "$DATA_DIR"

echo "=== RUNTIME START ==="
echo "PWD=$(pwd) USER=$(id -un 2>/dev/null || echo unknown)"
echo "HOST=$HOST PORT=$PORT"

OMNIROUTE_BIN="$(command -v omniroute || true)"

if [ -z "$OMNIROUTE_BIN" ] && [ -x "/usr/local/bin/omniroute" ]; then
  OMNIROUTE_BIN="/usr/local/bin/omniroute"
fi

if [ -z "$OMNIROUTE_BIN" ]; then
  echo "ERROR: omniroute binary not found!" >&2
  exit 127
fi

echo "Found OmniRoute: $OMNIROUTE_BIN"

# ==========================================
# GITHUB BACKUP CONFIGURATION
# ==========================================

if [ -n "${GITHUB_TOKEN:-}" ] &&
   [ -n "${GITHUB_USER:-}" ] &&
   [ -n "${BACKUP_REPO_NAME:-}" ]; then

  REPO_URL="https://${GITHUB_TOKEN}@github.com/${GITHUB_USER}/${BACKUP_REPO_NAME}.git"

  rm -rf "$BACKUP_DIR"

  if git clone --depth 1 "$REPO_URL" "$BACKUP_DIR"; then

    echo "[Backup] Repository connected."

    if [ ! -s "$DATA_DIR/storage.sqlite" ] &&
       [ -s "$BACKUP_DIR/storage.sqlite" ]; then

      cp "$BACKUP_DIR/storage.sqlite" "$DATA_DIR/storage.sqlite"
      echo "[Backup] Database restored from GitHub."

    elif [ -s "$DATA_DIR/storage.sqlite" ]; then
      echo "[Backup] Existing local database preserved."
    else
      echo "[Backup] No previous database found."
    fi

    if ! command -v sqlite3 >/dev/null 2>&1; then
      echo "[Backup] ERROR: sqlite3 command not found."
    else

      (
        cd "$BACKUP_DIR" || exit 1

        git config user.email "backup@omniroute.local"
        git config user.name "OmniRoute Backup"

        echo "[Backup] Automatic backup started. Interval: 60 seconds."

        while true; do
          sleep 60

          if [ ! -s "$DATA_DIR/storage.sqlite" ]; then
            echo "[Backup] Database not ready."
            continue
          fi

          TEMP_BACKUP="$BACKUP_DIR/storage.sqlite.tmp.$$"

          rm -f "$TEMP_BACKUP"

          # Create a consistent SQLite backup.
          if sqlite3 "$DATA_DIR/storage.sqlite" ".backup '$TEMP_BACKUP'"; then

            if [ ! -s "$TEMP_BACKUP" ]; then
              echo "[Backup] ERROR: Backup file is empty."
              rm -f "$TEMP_BACKUP"
              continue
            fi

            # Validate the new database.
            CHECK="$(sqlite3 "$TEMP_BACKUP" "PRAGMA integrity_check;" 2>&1)"
            CHECK_STATUS=$?

            if [ "$CHECK_STATUS" -eq 0 ] && [ "$CHECK" = "ok" ]; then

              # Replace previous backup only after validation.
              mv "$TEMP_BACKUP" "$BACKUP_DIR/storage.sqlite"

              echo "[Backup] SQLite integrity check passed."

              # Push only when database has changed.
              if [ -n "$(git status --porcelain -- storage.sqlite)" ]; then

                git add storage.sqlite

                if git commit -m "Auto-backup $(date -u +%Y-%m-%dT%H:%M:%SZ)" >/dev/null 2>&1; then

                  if git push origin HEAD >/dev/null 2>&1; then
                    echo "[Backup] SUCCESS: GitHub backup uploaded."
                  else
                    echo "[Backup] ERROR: GitHub push failed."
                  fi

                fi
              else
                echo "[Backup] No database changes. Skipping commit."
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

    fi

  else
    echo "[Backup] WARNING: Could not clone GitHub repository."
  fi

else
  echo "[Backup] GitHub credentials are not configured."
fi

# ==========================================
# START OMNIROUTE
# ==========================================

echo "Starting OmniRoute on $HOST:$PORT..."

exec "$OMNIROUTE_BIN"
