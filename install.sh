#!/usr/bin/env bash
#
# install.sh — put `backbones` on your PATH. Zero-dependency; nothing is compiled.
# Re-runnable and non-destructive (updates the symlink in place).
# `./install.sh --uninstall` removes it again.
#
set -euo pipefail

REPO="$(cd "$(dirname "$0")" && pwd)"
SRC="$REPO/scripts/backbones.sh"

# ./install.sh --uninstall — remove the `backbones` symlink(s) that point into this repo.
if [ "${1:-}" = "--uninstall" ]; then
  removed=0
  for d in "$HOME/.local/bin" "$HOME/bin" "/usr/local/bin"; do
    # On Windows it is a launcher script, not a link.
    if [ -f "$d/backbones" ] && [ ! -L "$d/backbones" ] && grep -qF "exec bash \"$SRC\"" "$d/backbones"; then
      rm -f "$d/backbones" && echo "✓ removed $d/backbones" && removed=1
    fi
    # `bones` is the command's name before it became `backbones`.
    for l in "$d/backbones" "$d/bones"; do
      [ -L "$l" ] || continue
      case "$(readlink "$l")" in
        "$SRC"|"$REPO/scripts/bones.sh") rm -f "$l" && echo "✓ removed $l" && removed=1 ;;
      esac
    done
  done
  [ "$removed" -eq 1 ] || echo "install: no backbones symlink pointing at $SRC found — nothing to remove."
  exit 0
fi
case "${1:-}" in
  "") ;;
  -h|--help) echo "usage: ./install.sh [--uninstall]"; exit 0 ;;
  *) echo "install: unknown option '$1' (usage: ./install.sh [--uninstall])" >&2; exit 2 ;;
esac
[ -f "$SRC" ] || { echo "install: can't find $SRC — run this from the repo root." >&2; exit 1; }
chmod +x "$REPO/scripts/"*.sh 2>/dev/null || true

# Pick a bin dir that is on PATH and writable without sudo.
pick_bindir() {
  local d
  for d in "$HOME/.local/bin" "$HOME/bin" "/usr/local/bin"; do
    case ":$PATH:" in *":$d:"*) [ -d "$d" ] && [ -w "$d" ] && { printf '%s' "$d"; return 0; } ;; esac
  done
  # none on PATH yet — create ~/.local/bin
  mkdir -p "$HOME/.local/bin"; printf '%s' "$HOME/.local/bin"
}
BIN="$(pick_bindir)"
rm -f "$BIN/backbones"
ln -s "$SRC" "$BIN/backbones" 2>/dev/null || true
# Git Bash on Windows copies instead of linking, and a copy can't find the files
# beside the original: put a one-line launcher there instead.
if [ ! -L "$BIN/backbones" ]; then
  printf '#!/usr/bin/env bash\nexec bash "%s" "$@"\n' "$SRC" > "$BIN/backbones"
  chmod +x "$BIN/backbones"
fi
echo "✓ linked  $BIN/backbones → $SRC"

# Is BIN actually on PATH in this shell?
case ":$PATH:" in
  *":$BIN:"*) : ;;
  *) cat <<EOF

⚠  $BIN is not on your PATH yet. Add this to your shell profile, then restart it:

     export PATH="$BIN:\$PATH"
EOF
  ;;
esac

cat <<EOF

Next steps
  backbones doctor                 # verify your environment (sha, git, loop.sh, gpg)
  cp $REPO/bonesrc.example ~/.bonesrc   # then set owner = your name
  backbones init -t .              # start a pipeline in the current project

Shell completion (optional)
  bash:  echo 'source $REPO/completions/backbones.bash' >> ~/.bashrc
  zsh :  echo 'fpath=($REPO/completions \$fpath); autoload -U compinit; compinit' >> ~/.zshrc

Use with Claude Code (optional)
  ln -s $REPO/claude-code-skill/backbones-pipeline ~/.claude/skills/backbones-pipeline
  ln -s $REPO/claude-code-skill/ship-pipeline  ~/.claude/skills/ship-pipeline
  # then say "backbones pipeline" or run /backbonespipeline in a session
EOF
