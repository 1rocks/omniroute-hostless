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
echo "PWD=$(pwd) USER=$(id -un 2>/dev/null || echo unknown) HOST=$HOST PORT=$PORT"
echo "PATH=$PATH"

OMNIROUTE_BIN="$(command -v omniroute || true)"

if [ -z "$OMNIROUTE_BIN" ] && [ -x "/usr/local/bin/omniroute" ]; then
  OMNIROUTE_BIN="/usr/local/bin/omniroute"
fi

if [ -z "$OMNIROUTE_BIN" ]; then
  echo "ERROR: omniroute binary not found!" >&2
  echo "npm global prefix: $(npm prefix -g 2>/dev/null || echo unavailable)" >&2
  ls -la /usr/local/bin 2>&1 || true
  exit 127
fi

echo "Found omniroute at: $OMNIROUTE_BIN"
echo "Starting OmniRoute on $HOST:$PORT using $DATA_DIR..."

if [ -n "${GITHUB_TOKEN:-}" ] && [ -n "${GITHUB_USER:-}" ] && [ -n "${BACKUP_REPO_NAME:-}" ]; then

  REPO_URL="https://${GITHUB_TOKEN}@github.com/${GITHUB_USER}/${BACKUP_REPO_NAME}.git"

  rm -rf "$BACKUP_DIR"

  if git clone --depth 1 "$REPO_URL" "$BACKUP_DIR" 2>/dev/null; then

    if [ ! -s "$DATA_DIR/storage.sqlite" ] && [ -s "$BACKUP_DIR/storage.sqlite" ]; then
      cp "$BACKUP_DIR/storage.sqlite" "$DATA_DIR/storage.sqlite"
      echo "[Backup] Restored database from GitHub."
    elif [ -s "$DATA_DIR/storage.sqlite" ]; then
      echo "[Backup] Local database exists. Skipping restore."
    else
      echo "[Backup] No existing database backup found."
    fi

    (
      cd "$BACKUP_DIR" || exit 0

      git config user.email "backup@omniroute.local"
      git config user.name "OmniRoute Backup"

      while true; do
        sleep 300

        if [ -s "$DATA_DIR/storage.sqlite" ]; then

          TEMP_BACKUP="$BACKUP_DIR/storage.sqlite.tmp"

          rm -f "$TEMP_BACKUP"

          if sqlite3 "$DATA_DIR/storage.sqlite" ".backup $TEMP_BACKUP" 2>/dev/null; then

            CHECK="$(sqlite3 "$TEMP_BACKUP" "PRAGMA integrity_check;" 2>/dev/null || true)"

            if [ "$CHECK" = "ok" ]; then
              mv "$TEMP_BACKUP" "$BACKUP_DIR/storage.sqlite"

              if [ -n "$(git status --porcelain -- storage.sqlite)" ]; then
                git add storage.sqlite

                if git commit -m "Auto-backup $(date -u +%Y-%m-%dT%H:%M:%SZ)" >/dev/null 2>&1; then
                  if git push origin HEAD >/dev/null 2>&1; then
                    echo "[Backup] Database backup pushed successfully."
                  else
                    echo "[Backup] ERROR: GitHub push failed."
                  fi
                fi
              fi
            else
              echo "[Backup] WARNING: Integrity check failed. Keeping previous backup."
              rm -f "$TEMP_BACKUP"
            fi

          else
            echo "[Backup] ERROR: SQLite backup operation failed."
            rm -f "$TEMP_BACKUP"
          fi
        fi
      done
    ) &

  else
    echo "[Backup] WARNING: Could not clone backup repository."
  fi
else
  echo "[Backup] GitHub backup credentials are not configured."
fi

exec "$OMNIROUTE_BIN" serve --no-open --port "$APP_PORT"
