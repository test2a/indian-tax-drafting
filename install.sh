#!/usr/bin/env bash
# install.sh — install the OpenCode port of indian-tax-drafting.
#
# Copies the pre-built tree in dist/opencode/ into OpenCode's discovery paths
# and resolves the @PLUGIN_ROOT@ token to the real install directory.
#
#   ./install.sh              install (or reinstall)
#   ./install.sh --uninstall  remove, restoring anything replaced
#   ./install.sh --dry-run    show what would change, write nothing
#
# Installed layout (OpenCode discovers skills/ and agents/ directly):
#   ~/.config/opencode/skills/<skill-id>/SKILL.md     13 skills
#   ~/.config/opencode/agents/<name>.md               6 pipeline subagents
#   ~/.config/opencode/skills/indian-tax-drafting/    index skill + MANIFEST
#   ~/.local/bin/itd-pair-docx                        Markdown -> .docx helper
#
# Only the skill directories named in MANIFEST.json and the six agent files are
# managed. Anything else in those folders is left alone. A file or directory
# this installer replaces is moved to a timestamped backup first and put back
# by --uninstall.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$REPO_DIR/dist/opencode"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
WORK_DIR="$CONFIG_HOME/opencode"
SKILLS_DIR="$WORK_DIR/skills"
AGENTS_DIR="$WORK_DIR/agents"
META_DIR="$SKILLS_DIR/indian-tax-drafting"
MANIFEST="$SRC/MANIFEST.json"
BIN_DIR="${XDG_BIN_HOME:-$HOME/.local/bin}"
WRAPPER="$BIN_DIR/itd-pair-docx"
BACKUP_DIR="$SKILLS_DIR/.indian-tax-drafting-backups"
BACKUP_LOG="$BACKUP_DIR/index.tsv"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

DRY_RUN=0
UNINSTALL=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --uninstall) UNINSTALL=1 ;;
    -h|--help) sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

run() {
  if [ "$DRY_RUN" -eq 1 ]; then echo "  would: $*"; else "$@"; fi
}

need_manifest() {
  [ -f "$MANIFEST" ] || {
    echo "ERROR: $MANIFEST is missing." >&2
    echo "       This checkout is incomplete. Rebuild it with:" >&2
    echo "         python3 scripts/build-opencode.py" >&2
    exit 1
  }
}

manifest_ids() {
  # $1 = "skills" or "agents"
  python3 - "$MANIFEST" "$1" <<'PY'
import json, sys
manifest = json.load(open(sys.argv[1], encoding="utf-8"))
print(" ".join(entry["id"] for entry in manifest[sys.argv[2]]))
PY
}

backup() {
  # backup <path> <name>   — records an entry so --uninstall can restore it
  [ -e "$1" ] || return 0
  local saved="$BACKUP_DIR/$STAMP/$2"
  mkdir -p "$(dirname "$saved")"
  cp -a "$1" "$saved"
  printf '%s\t%s\n' "$1" "$saved" >> "$BACKUP_LOG.tmp"
  echo "  backed up $1"
}

uninstall() {
  local skill agent
  local -a skills agents_list
  if [ -f "$MANIFEST" ]; then
    read -r -a skills <<< "$(manifest_ids skills)"
    read -r -a agents_list <<< "$(manifest_ids agents)"
  else
    echo "ERROR: MANIFEST.json not found; cannot determine what to remove." >&2
    exit 1
  fi

  echo "Uninstalling indian-tax-drafting from $WORK_DIR"
  run rm -f "$WRAPPER"
  for agent in "${agents_list[@]}"; do
    run rm -f "$AGENTS_DIR/$agent.md"
  done
  for skill in "${skills[@]}"; do
    run rm -rf "$SKILLS_DIR/$skill"
  done

  if [ -f "$BACKUP_LOG" ]; then
    tac "$BACKUP_LOG" | while IFS=$'\t' read -r original saved; do
      [ -n "$original" ] && [ -e "$saved" ] || continue
      run rm -rf "$original"
      run mkdir -p "$(dirname "$original")"
      run cp -a "$saved" "$original"
      echo "  restored $original"
    done
  fi
  [ "$DRY_RUN" -eq 1 ] || rm -rf "$BACKUP_DIR"

  echo "Done. Run /reload in OpenCode to drop the skills from the list."
}

install() {
  need_manifest
  local skill agent
  local -a skills agents_list
  read -r -a skills <<< "$(manifest_ids skills)"
  read -r -a agents_list <<< "$(manifest_ids agents)"

  echo "Installing indian-tax-drafting (OpenCode port) into $WORK_DIR"
  run mkdir -p "$SKILLS_DIR" "$AGENTS_DIR" "$BACKUP_DIR"
  [ "$DRY_RUN" -eq 1 ] || : > "$BACKUP_LOG.tmp"

  # Preserve anything with a colliding name before replacing it.
  for skill in "${skills[@]}"; do
    backup "$SKILLS_DIR/$skill" "skills/$skill"
  done
  for agent in "${agents_list[@]}"; do
    backup "$AGENTS_DIR/$agent.md" "agents/$agent.md"
  done

  for skill in "${skills[@]}"; do
    run rm -rf "$SKILLS_DIR/$skill"
    run cp -a "$SRC/skills/$skill" "$SKILLS_DIR/$skill"
  done
  for agent in "${agents_list[@]}"; do
    run cp -a "$SRC/agents/$agent.md" "$AGENTS_DIR/$agent.md"
  done
  run mkdir -p "$META_DIR/license"
  run cp -a "$MANIFEST" "$META_DIR/MANIFEST.json"
  if [ -d "$SRC/license" ]; then
    run cp -a "$SRC/license/." "$META_DIR/license/"
  fi

  if [ "$DRY_RUN" -eq 0 ]; then
    [ -s "$BACKUP_LOG.tmp" ] && mv "$BACKUP_LOG.tmp" "$BACKUP_LOG" || rm -f "$BACKUP_LOG.tmp"
    # Resolve the install-time token everywhere it appears, including agents.
    local file
    while IFS= read -r -d '' file; do
      python3 - "$file" "$SKILLS_DIR" <<'PY'
import sys
path, root = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as handle:
    text = handle.read()
if "@PLUGIN_ROOT@" in text:
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text.replace("@PLUGIN_ROOT@", root))
PY
    done < <({ grep -rlZ '@PLUGIN_ROOT@' "$SKILLS_DIR" 2>/dev/null; \
               grep -lZ '@PLUGIN_ROOT@' "$AGENTS_DIR"/*.md 2>/dev/null; } || true)

    python3 - "$META_DIR/MANIFEST.json" "$META_DIR/installed.json" "$SKILLS_DIR" "$WORK_DIR" "$BACKUP_DIR" <<'PY'
import json, os, sys
manifest_path, out_path, plugin_root, work_dir, backup_dir = sys.argv[1:6]
with open(manifest_path, encoding="utf-8") as handle:
    manifest = json.load(handle)
record = {
    "name": manifest["name"],
    "version": manifest["version"],
    "source": manifest["upstream"],
    "license": manifest["license"],
    "plugin_root": plugin_root,
    "config_root": work_dir,
    "backups_dir": backup_dir if os.path.isdir(backup_dir) else None,
    "skills": [skill["id"] for skill in manifest["skills"]],
    "agents": [agent["id"] for agent in manifest["agents"]],
}
with open(out_path, "w", encoding="utf-8") as handle:
    json.dump(record, handle, indent=2)
    handle.write("\n")
PY

    # Markdown -> .docx helper, so `itd-pair-docx draft.md` just works.
    # Prefers the cross-platform Python pairer; falls back to the shipped
    # bash script only if the Python one is absent.
    if mkdir -p "$BIN_DIR" 2>/dev/null; then
      local py
      py="$(command -v python3 || command -v python || echo python3)"
      cat > "$WRAPPER" <<WRAP
#!/usr/bin/env bash
# Convert a Markdown output of indian-tax-drafting into a filed-style .docx.
PAIRER_SKILLS="$SKILLS_DIR"
if [ -f "\$PAIRER_SKILLS/_tax_drafting_base/pair_md_to_docx.py" ]; then
  exec "$py" "\$PAIRER_SKILLS/_tax_drafting_base/pair_md_to_docx.py" "\$@"
fi
exec bash "\$PAIRER_SKILLS/_tax_drafting_base/pair_md_to_docx.sh" "\$@"
WRAP
      chmod +x "$WRAPPER"
    fi
  else
    echo "  would: resolve @PLUGIN_ROOT@ -> $SKILLS_DIR"
    echo "  would: write $META_DIR/installed.json"
    echo "  would: write $WRAPPER"
  fi

  # ---- dependency report -------------------------------------------------
  echo
  echo "Dependencies:"
  if command -v pandoc >/dev/null 2>&1; then
    echo "  pandoc      : $(pandoc --version | head -1)"
  else
    echo "  pandoc      : MISSING - Markdown -> .docx conversion unavailable"
    echo "                install pandoc, or: python3 -m pip install --user pypandoc_binary"
  fi
  if python3 -c 'import docx' >/dev/null 2>&1; then
    echo "  python-docx : present"
  else
    echo "  python-docx : MISSING - table-width fix unavailable"
    echo "                install with: python3 -m pip install --user python-docx"
  fi

  echo
  echo "Installed ${#skills[@]} skills and ${#agents_list[@]} agents."
  echo "OpenCode picks these up live; run /reload if the skill list looks stale."
  echo "Try: \"draft a Form 35 CIT(A) appeal\" or load the indian-tax-drafting skill."
}

if [ "$UNINSTALL" -eq 1 ]; then uninstall; else install; fi
