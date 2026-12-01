# OpenCode port

This repository is the upstream Claude Code plugin plus an installable **OpenCode** build in
`dist/opencode/`. The Claude plugin is untouched: `.claude-plugin/`, the `${CLAUDE_PLUGIN_ROOT}`
references in `skills/`, and the `agents/<name>/<name>.md` layout all stay exactly as upstream
shipped them.

Nothing here is needed to use the plugin in Claude Code or Claude Desktop.

## Install

```bash
git clone https://github.com/test2a/indian-tax-drafting.git
cd indian-tax-drafting
./install.sh
```

On Windows (PowerShell 5.1 or later):

```powershell
git clone https://github.com/test2a/indian-tax-drafting.git
cd indian-tax-drafting
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

| Command | Effect |
| --- | --- |
| `./install.sh` / `.\install.ps1` | install or reinstall into `~/.config/opencode` |
| `--dry-run` / `-DryRun` | print every change, write nothing |
| `--uninstall` / `-Uninstall` | remove the port, restoring anything it replaced |

Both scripts honour `XDG_CONFIG_HOME` (default `~/.config`) and `XDG_BIN_HOME` (default
`~/.local/bin`), so they also work for a throwaway test:

```bash
XDG_CONFIG_HOME=/tmp/oc-test ./install.sh
```

```powershell
$env:XDG_CONFIG_HOME = "$env:TEMP\oc-test"; .\install.ps1
```

### What lands on disk

```
~/.config/opencode/
├── skills/
│   ├── cit-appeals-form-35-draft/SKILL.md          # 10 case-type skills
│   ├── _drafting_common/SKILL.md                   # shared rules (hidden from the model list)
│   ├── _tax_drafting_base/SKILL.md                  # pleading skeleton (hidden)
│   ├── section-…-draft/SKILL.md
│   └── indian-tax-drafting/                         # index skill + MANIFEST.json + licence
└── agents/
    ├── reader.md  format.md  drafter.md
    └── verifier.md  refiner.md  overseer.md
```

Plus `itd-pair-docx` (a shell script on macOS/Linux, `itd-pair-docx.cmd` on Windows), which converts a
Markdown output into the filed-style Word document using the shipped `reference.docx`.

### Install locations on each OS

Both installers write to `~/.config/opencode` by default, which is OpenCode's documented global
configuration directory on every platform:

| OS | Resolved path |
| --- | --- |
| Linux | `/home/<you>/.config/opencode` |
| macOS | `/Users/<you>/.config/opencode` |
| Windows | `C:\Users\<you>\.config\opencode` |

If your build reads configuration from a different root (for example because `XDG_CONFIG_HOME` is
set), point the installer at it. Both scripts honour the same variables, so install, reinstall and
uninstall all agree:

```bash
XDG_CONFIG_HOME=/custom/root ./install.sh
```

```powershell
$env:XDG_CONFIG_HOME = "$env:APPDATA"; .\install.ps1
```

OpenCode discovers both directories automatically; run `/reload` if the skill list looks stale.

### Safety

The installer manages only the skill directories and agent files named in
`dist/opencode/MANIFEST.json`. Anything else in `~/.config/opencode` is untracked and left alone. A
file or directory whose name collides with a managed one is copied to
`~/.config/opencode/skills/.indian-tax-drafting-backups/<timestamp>/` before it is replaced, and
`--uninstall` puts it back.

## How the port is generated

`scripts/build-opencode.py` reads the Claude sources and writes `dist/opencode/`. The four
translations it performs:

| Claude Code | OpenCode |
| --- | --- |
| `allowed-tools: Read, Write, …` | `mode: subagent` + an ordered `permissions` list |
| no permission data | pipeline stages get `subagent: deny` (stages stay sequential); read-only stages also get `edit: deny` |
| `${CLAUDE_PLUGIN_ROOT}` | the token `@PLUGIN_ROOT@`, resolved by `install.sh` to the real path |
| `agents/<name>/<name>.md` | flat `agents/<name>.md` |

Two `_`-prefixed skills are reference material that the case-type skills extend, so they are marked
`disable-model-invocation: true`: still loadable by ID, never advertised as standalone tasks. An
extra `indian-tax-drafting` index skill documents the six-stage pipeline as the entry point.

## Requirements

| Need | For |
| --- | --- |
| Python 3.8+ | `install.sh` / `install.ps1` (JSON and token handling) and `scripts/build-opencode.py` |
| `pandoc` | Markdown → `.docx` output |
| `python-docx` | `.docx` table-width fix and assembly |
| — | everything else is plain files |

`install.sh` reports missing dependencies at the end instead of failing the install. A working
`pandoc` can come from the system package manager or from `python3 -m pip install --user
pypandoc_binary`.

### Windows setup

```powershell
winget install --id JohnMacFarlane.Pandoc -e
py -3 -m pip install --user python-docx
```

`choco install pandoc` and `scoop install pandoc` work as alternatives. The pairer is pure Python and
finds `pandoc` on `PATH`, so `itd-pair-docx draft-v1.md` works from PowerShell, CMD, or an agent
shell. Use `py -3` where the docs say `python3`.

`install.ps1` adds its helper directory (`~\.local\bin` by default) to your **user** `PATH` so
`itd-pair-docx` resolves in new terminals. `-NoPathUpdate` skips that, and `-Uninstall` removes the
entry only if this install added it. Useful switches:

| Switch | Effect |
| --- | --- |
| `-ConfigRoot <dir>` | install into an explicit OpenCode config root |
| `-BinRoot <dir>` | write the helper `.cmd` somewhere else |
| `-NoPathUpdate` | leave `PATH` untouched |
| `-DryRun` | print every action, write nothing |
| `-Uninstall` | remove the port and restore replaced files |

If the skills do not appear, confirm the resolved root with the summary line the installer prints,
or pass it explicitly:

```powershell
.\install.ps1 -ConfigRoot "$env:USERPROFILE\.config"
```

PowerShell 5.1 (Windows 10/11 default) and PowerShell 7 are both supported; run with
`powershell -ExecutionPolicy Bypass -File .\install.ps1` if your execution policy blocks scripts.

## Maintenance

`dist/opencode/` is generated but **committed**, so users install without running Python. That means
it can drift from the sources. The rule is:

```bash
git fetch upstream
git merge upstream/main        # or cherry-pick
python3 scripts/build-opencode.py
git add dist/opencode && git commit -m "chore: regenerate OpenCode dist"
```

CI (`.github/workflows/opencode.yml`) rebuilds the tree on every push and fails if the committed
`dist/` differs from what the generator produces, so a forgotten regeneration cannot reach users.

## Testing

One cross-platform suite covers the whole port and runs on Linux, macOS and Windows:

```bash
python3 scripts/test-opencode-port.py
```

It checks the manifest, generated frontmatter, token placement, that `dist/` is reproducible, the
install/uninstall round trip, wrapper contents, and a real Markdown → `.docx` conversion (skipped with
a message when pandoc is absent). CI runs it on Linux and Windows, plus a PowerShell 5.1 parse check
and a CMD-driven conversion on Windows. macOS shares the POSIX installer and pairer exercised on
Linux, so run the suite locally there (it has no platform-specific code); CI omits a macOS runner
because those jobs are frequently cancelled while queued.

## Troubleshooting

**The skills don't appear.** Confirm `~/.config/opencode/skills/<id>/SKILL.md` exists, then run
`/reload`. Skill IDs come from the directory name, not the frontmatter `name`.

**The CLI says `Database is not empty and has no session table`.** Unrelated to this port. The
OpenChamber desktop app bundles a newer OpenCode server than the npm `opencode` CLI, and both write
the same database; when the newer build migrates the schema, the older CLI cannot open it. Give the
CLI its own data directory (`XDG_DATA_HOME=~/.local/share/opencode-cli opencode …`) or keep it
pinned to the version the app ships.

**`.docx` conversion fails.** `itd-pair-docx` needs both `pandoc` and `python-docx`; the installer
prints which one is missing.

## Licence

MIT, unchanged from upstream. `LICENSE`, `NOTICE.md` and `PRIVACY.md` are copied into
`dist/opencode/license/` and into the installed index skill directory. The OpenCode port is an
addition by [@test2a](https://github.com/test2a); upstream is
[Wolfgangrush/indian-tax-drafting](https://github.com/Wolfgangrush/indian-tax-drafting).
