#!/usr/bin/env bash
#
# install-alias.sh — register a shell alias for start-all.sh in zshrc/bashrc.
#
# Examples:
#   ./install-alias.sh                  # detect shell, add "mac-optimize"
#   ./install-alias.sh --name macopt    # choose a different alias name
#   ./install-alias.sh --shell bash     # write to ~/.bashrc
#   ./install-alias.sh --dry-run        # preview without writing
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
START_ALL="$SCRIPT_DIR/start-all.sh"
DEFAULT_ALIAS="mac-optimize"

ALIAS_NAME="$DEFAULT_ALIAS"
SHELL_CHOICE=""
RC_FILE=""
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: ./install-alias.sh [options]

Adds an alias for start-all.sh to your shell startup file.

Options:
  --name NAME       Alias name (default: mac-optimize)
  --shell zsh|bash  Shell to configure (default: detect from $SHELL)
  --rc FILE         Explicit startup file (overrides --shell)
  --dry-run         Show what would be added without writing
  -h, --help        Show this help

After running, reload your shell:
  source ~/.zshrc      # zsh
  source ~/.bashrc     # bash
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --name)
      [[ $# -ge 2 ]] || { echo "Missing value for --name" >&2; exit 1; }
      ALIAS_NAME="$2"
      shift 2
      ;;
    --shell)
      [[ $# -ge 2 ]] || { echo "Missing value for --shell" >&2; exit 1; }
      SHELL_CHOICE="$2"
      shift 2
      ;;
    --rc)
      [[ $# -ge 2 ]] || { echo "Missing value for --rc" >&2; exit 1; }
      RC_FILE="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! "$ALIAS_NAME" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]]; then
  echo "Invalid alias name: $ALIAS_NAME" >&2
  echo "Use letters, numbers, underscores, and hyphens; start with a letter or underscore." >&2
  exit 1
fi

if [[ ! -f "$START_ALL" ]]; then
  echo "Missing start-all.sh next to this installer: $START_ALL" >&2
  exit 1
fi

if [[ ! -x "$START_ALL" ]]; then
  echo "start-all.sh is not executable. Run: chmod +x \"$START_ALL\"" >&2
  exit 1
fi

if [[ -z "$RC_FILE" ]]; then
  if [[ -z "$SHELL_CHOICE" ]]; then
    case "$(basename "${SHELL:-}")" in
      zsh) SHELL_CHOICE=zsh ;;
      bash) SHELL_CHOICE=bash ;;
      *)
        echo "Could not detect your shell from \$SHELL." >&2
        echo "Use --shell zsh|bash or --rc FILE." >&2
        exit 1
        ;;
    esac
  fi

  case "$SHELL_CHOICE" in
    zsh) RC_FILE="${ZDOTDIR:-$HOME}/.zshrc" ;;
    bash) RC_FILE="$HOME/.bashrc" ;;
    *)
      echo "Unsupported shell: $SHELL_CHOICE (use zsh or bash)" >&2
      exit 1
      ;;
  esac
fi

case "$RC_FILE" in
  "~/"*) RC_FILE="$HOME/${RC_FILE#"~/"}" ;;
esac

RC_DIR="$(dirname -- "$RC_FILE")"
if [[ ! -d "$RC_DIR" ]]; then
  echo "Directory does not exist: $RC_DIR" >&2
  exit 1
fi

if [[ "$START_ALL" == *"'"* ]]; then
  echo "The script path contains a single quote, which this installer does not support:" >&2
  echo "  $START_ALL" >&2
  exit 1
fi

ALIAS_LINE="alias $ALIAS_NAME='$START_ALL'"
MARKER_BEGIN="# >>> macbook-air-optimize-tool >>>"
MARKER_END="# <<< macbook-air-optimize-tool <<<"

if [[ -f "$RC_FILE" ]]; then
  if grep -Fxq "$ALIAS_LINE" "$RC_FILE"; then
    echo "Alias '$ALIAS_NAME' is already registered in $RC_FILE."
    echo "Reload with: source \"$RC_FILE\""
    exit 0
  fi

  if grep -Eq "^[[:space:]]*alias[[:space:]]+$ALIAS_NAME=" "$RC_FILE"; then
    echo "Alias '$ALIAS_NAME' already exists in $RC_FILE with a different definition:" >&2
    grep -En "^[[:space:]]*alias[[:space:]]+$ALIAS_NAME=" "$RC_FILE" >&2
    echo "Remove or rename it, or choose another name with --name." >&2
    exit 1
  fi
fi

BLOCK="$MARKER_BEGIN
$ALIAS_LINE
$MARKER_END"

if (( DRY_RUN )); then
  echo "Would add to $RC_FILE:"
  echo
  echo "$BLOCK"
  exit 0
fi

# Keep the new block on its own line even if the file has no trailing newline.
if [[ -s "$RC_FILE" ]] && [[ "$(tail -c 1 "$RC_FILE" | wc -l | tr -d ' ')" == "0" ]]; then
  printf '\n' >> "$RC_FILE"
fi

printf '\n%s\n' "$BLOCK" >> "$RC_FILE"

echo "Added alias '$ALIAS_NAME' to $RC_FILE:"
echo "  $ALIAS_LINE"
echo
echo "Reload your shell with:"
echo "  source \"$RC_FILE\""
echo "Then run: $ALIAS_NAME"
