#!/bin/bash
# pre-command.sh
#
# Runs before Copilot executes a terminal command.
# Blocks dangerous operations with a specific reason for each.
#
# Input (stdin): JSON with { "command": "..." }
# Output (stdout):
#   block:  { "continue": false, "hookSpecificOutput": { "permissionDecision": "deny", "permissionDecisionReason": "..." } }
#   allow:  { "continue": true }

set -euo pipefail

input=$(cat)
command=$(echo "$input" | jq -r ".command // empty")

block() {
  local reason=$1
  echo "{\"continue\": false, \"hookSpecificOutput\": {\"permissionDecision\": \"deny\", \"permissionDecisionReason\": \"[pre-command guard] $reason\"}}"
  exit 0
}

# git push --force without --force-with-lease
if echo "$command" | grep -qE 'git[[:space:]]+push\b.*--force\b'; then
  if ! echo "$command" | grep -q '\-\-force-with-lease'; then
    block "Force push without --force-with-lease is blocked. Use --force-with-lease to avoid overwriting commits you haven't seen. Example: git push --force-with-lease origin <branch>"
  fi
fi

# rm -rf on root or home paths
if echo "$command" | grep -qE 'rm[[:space:]]+-rf[[:space:]]+(\/[^/[:space:]]*\/?([[:space:]]|$)|~\/)'; then
  block "Deleting root-level or home directories is blocked. Specify a project-relative path instead."
fi

# DROP TABLE / DROP DATABASE / DROP SCHEMA
if echo "$command" | grep -qiE 'DROP[[:space:]]+(TABLE|DATABASE|SCHEMA)\b'; then
  block "DROP TABLE / DROP DATABASE / DROP SCHEMA is blocked. If this is intentional, run the command manually in your DB client with a backup in place."
fi

# DELETE FROM without WHERE
if echo "$command" | grep -qiE 'DELETE[[:space:]]+FROM[[:space:]]+[[:alnum:]_]+'; then
  if ! echo "$command" | grep -qi 'WHERE'; then
    block "DELETE FROM without a WHERE clause is blocked — this deletes all rows. Add a WHERE clause, or run the statement manually in your DB client if a full wipe is intentional."
  fi
fi

# TRUNCATE TABLE
if echo "$command" | grep -qiE 'TRUNCATE[[:space:]]+TABLE\b'; then
  block "TRUNCATE TABLE is blocked. If a full table wipe is intentional, run it manually in your DB client with a backup in place."
fi

# chmod 777
if echo "$command" | grep -qE 'chmod[[:space:]]+777\b'; then
  block "chmod 777 grants world-writable permissions and is blocked. Use the minimum permissions required (e.g., 755 for executables, 644 for files)."
fi

# dotnet ef database drop without --force
if echo "$command" | grep -qiE 'dotnet[[:space:]]+ef[[:space:]]+database[[:space:]]+drop\b'; then
  if ! echo "$command" | grep -q '\-\-force'; then
    block "dotnet ef database drop without --force drops the database interactively, which may hang in CI. Confirm you are not targeting a shared or production database before proceeding."
  fi
fi

# Allow
echo '{"continue": true}'
