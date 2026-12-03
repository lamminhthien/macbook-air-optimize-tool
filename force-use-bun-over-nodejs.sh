#!/usr/bin/env bash
# bun-node-shim: make `node` resolve to bun in every new terminal.
# Usage: bun-node-shim.sh [install|uninstall|status]
set -euo pipefail

SHIM_DIR="${BUN_NODE_SHIM_DIR:-$HOME/.local/share/bun-node-shim}"
SHIM_BIN="$SHIM_DIR/bin"
MARK_BEGIN="# >>> bun-node-shim >>>"
MARK_END="# <<< bun-node-shim <<<"

# Files that get the PATH block (only existing ones are edited, except the main rc of your shell)
RC_FILES=(
  "$HOME/.zshrc" "$HOME/.zprofile"
  "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile"
)
FISH_CONF="$HOME/.config/fish/config.fish"

find_bun() {
  command -v bun 2>/dev/null || { [ -x "$HOME/.bun/bin/bun" ] && echo "$HOME/.bun/bin/bun"; } || true
}

write_shim() {
  mkdir -p "$SHIM_BIN"
  # Resolve bun at runtime so upgrades/moves of bun don't break the shim.
  cat > "$SHIM_BIN/node" <<'EOF'
#!/usr/bin/env bash
BUN_BIN="${BUN_NODE_SHIM_BUN:-$(PATH="${PATH//$(dirname "$0"):/}" command -v bun || true)}"
[ -z "$BUN_BIN" ] && [ -x "$HOME/.bun/bin/bun" ] && BUN_BIN="$HOME/.bun/bin/bun"
if [ -z "$BUN_BIN" ]; then
  echo "bun-node-shim: bun not found" >&2
  exit 127
fi

# Escape hatch: BUN_NODE_SHIM_OFF=1 node ... (needs real node on PATH after the shim)
if [ "${BUN_NODE_SHIM_OFF:-}" = "1" ]; then
  REAL="$(PATH="${PATH//$(dirname "$0"):/}" command -v node || true)"
  [ -n "$REAL" ] && exec "$REAL" "$@"
  echo "bun-node-shim: no real node found" >&2; exit 127
fi

if [ "$#" -eq 0 ]; then
  exec "$BUN_BIN" repl
fi
if [ "$#" -eq 1 ] && { [ "$1" = "-v" ] || [ "$1" = "--version" ]; }; then
  exec "$BUN_BIN" -e 'console.log(process.version)'
fi
exec "$BUN_BIN" "$@"
EOF
  chmod +x "$SHIM_BIN/node"
}

block_text() {
  cat <<EOF
$MARK_BEGIN
case ":\$PATH:" in
  *":$SHIM_BIN:"*) ;;
  *) export PATH="$SHIM_BIN:\$PATH" ;;
esac
export BUN_NODE_SHIM=1
$MARK_END
EOF
}

fish_block_text() {
  cat <<EOF
$MARK_BEGIN
if not contains -- "$SHIM_BIN" \$PATH
    set -gx PATH "$SHIM_BIN" \$PATH
end
set -gx BUN_NODE_SHIM 1
$MARK_END
EOF
}

strip_block() {
  local f="$1"
  [ -f "$f" ] || return 0
  grep -qF "$MARK_BEGIN" "$f" || return 0
  local tmp; tmp="$(mktemp)"
  awk -v b="$MARK_BEGIN" -v e="$MARK_END" '
    $0==b {skip=1; next}
    $0==e {skip=0; next}
    !skip {print}
  ' "$f" > "$tmp"
  cat "$tmp" > "$f"; rm -f "$tmp"
}

add_block() {
  local f="$1" kind="${2:-posix}"
  strip_block "$f"            # idempotent: remove old block, re-add at the END
  mkdir -p "$(dirname "$f")"
  touch "$f"
  { echo; if [ "$kind" = fish ]; then fish_block_text; else block_text; fi; } >> "$f"
  echo "  updated $f"
}

install() {
  local bun; bun="$(find_bun)"
  [ -z "$bun" ] && { echo "Error: 'bun' not found." >&2; exit 1; }
  echo "Using bun: $bun"
  write_shim
  echo "Shim written: $SHIM_BIN/node"

  for f in "${RC_FILES[@]}"; do
    # edit existing files; always ensure the current shell's rc exists
    case "${SHELL:-}" in
      */zsh)  [ "$f" = "$HOME/.zshrc" ] || [ "$f" = "$HOME/.zprofile" ] && touch "$f" ;;
      */bash) [ "$f" = "$HOME/.bashrc" ] && touch "$f" ;;
    esac
    [ -f "$f" ] && add_block "$f"
  done
  { [ -f "$FISH_CONF" ] || command -v fish >/dev/null 2>&1; } && add_block "$FISH_CONF" fish

  echo
  echo "Done. Open a NEW terminal and run:  which node && node -v"
}

uninstall() {
  for f in "${RC_FILES[@]}" "$FISH_CONF"; do
    strip_block "$f" && echo "  cleaned $f" || true
  done
  rm -rf "$SHIM_DIR"
  echo "Removed shim. Open a new terminal to get real Node back."
}

status() {
  echo "Shim file : $([ -x "$SHIM_BIN/node" ] && echo present || echo missing) ($SHIM_BIN/node)"
  for f in "${RC_FILES[@]}" "$FISH_CONF"; do
    [ -f "$f" ] && grep -qF "$MARK_BEGIN" "$f" && echo "Hooked in : $f"
  done
  echo "Active now: $(command -v node || echo 'no node on PATH')"
  [ "${BUN_NODE_SHIM:-}" = "1" ] && echo "This shell is using the shim." || echo "This shell is NOT using the shim (open a new one)."
}

case "${1:-install}" in
  install)   install ;;
  uninstall) uninstall ;;
  status)    status ;;
  *) echo "Usage: $0 [install|uninstall|status]" >&2; exit 2 ;;
esac