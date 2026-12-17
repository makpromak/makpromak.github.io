#!/usr/bin/env bash
set -euo pipefail

# Universal 1-line installer for @makpromak/agent-skills (50 Production AI Agent Skills)
# Usage:
#   curl -fsSL https://makpromak.github.io/install.sh | bash -s -- --recommend
#   curl -fsSL https://makpromak.github.io/install.sh | bash -s -- --pack saas-nextjs-supabase
#   curl -fsSL https://makpromak.github.io/install.sh | bash -s -- nextjs-15-app-router supabase-rls-auth-architect

REPO_URL="https://github.com/makpromak/agent-skills.git"
TARGET_CWD="$(pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "-> Fetching @makpromak/agent-skills (50 Production AI Agent Skills)..."
git clone --depth 1 -q "$REPO_URL" "$TMP_DIR/agent-skills"

if [ "$#" -eq 0 ] || [ "${1:-}" = "--recommend" ]; then
  node "$TMP_DIR/agent-skills/bin/agent-skills.mjs" recommend --cwd "$TARGET_CWD" --install "${@:2}"
else
  node "$TMP_DIR/agent-skills/bin/agent-skills.mjs" add --cwd "$TARGET_CWD" "$@"
fi
