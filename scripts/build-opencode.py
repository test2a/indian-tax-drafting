#!/usr/bin/env python3
"""Build the OpenCode distribution of indian-tax-drafting from the canonical
Claude-Code plugin sources in this repository.

Upstream files (``skills/``, ``agents/``, ``.claude-plugin/``) stay untouched so
the plugin keeps working inside Claude Code. This script emits a parallel,
installable OpenCode tree under ``dist/opencode/``:

  dist/opencode/skills/<id>/SKILL.md   OpenCode skills
  dist/opencode/agents/<name>.md       OpenCode subagents
  dist/opencode/MANIFEST.json          Skill/agent inventory stamped at build

The output is committed, so users install with ``install.sh`` and never have to
run this script. Run it again after pulling upstream changes:

    python3 scripts/build-opencode.py

Design notes
------------
* ``${CLAUDE_PLUGIN_ROOT}`` is Claude-specific, so every occurrence is replaced
  by the token ``@PLUGIN_ROOT@``. ``install.sh`` resolves that token to the
  real install directory on the user's machine.
* Claude's ``allowed-tools`` frontmatter is translated into OpenCode V2 agent
  frontmatter: ``mode: subagent`` plus an ordered ``permissions`` list.
* The two ``_``-prefixed base skills are reference material that case-type
  skills extend; they are marked ``disable-model-invocation`` so they stay
  loadable by ID without being advertised as standalone tasks.
* An extra index skill (``indian-tax-drafting``) documents the six-stage
  pipeline so a user can start there.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SKILLS_SRC = REPO / "skills"
AGENTS_SRC = REPO / "agents"
PLUGIN_JSON = REPO / ".claude-plugin" / "plugin.json"
DEST = REPO / "dist" / "opencode"

PLUGIN_ROOT_TOKEN = "@PLUGIN_ROOT@"
INDEX_SKILL_ID = "indian-tax-drafting"
PIPELINE = ["reader", "format", "drafter", "verifier", "refiner", "overseer"]


def fail(msg: str) -> "None":
    print(f"ERROR: {msg}", file=sys.stderr)
    raise SystemExit(1)


def split_frontmatter(text: str) -> tuple[str | None, str]:
    """Split ``---``-delimited YAML frontmatter from a Markdown body."""
    if not text.startswith("---\n"):
        return None, text
    end = text.find("\n---", 4)
    if end == -1:
        return None, text
    return text[4:end], text[end + 4:].lstrip("\n")


def scalar(frontmatter: str, key: str) -> str | None:
    """Read a single-line scalar out of the simple frontmatter used here."""
    match = re.search(rf"^{re.escape(key)}:\s*(.*)$", frontmatter, re.MULTILINE)
    if not match:
        return None
    value = match.group(1).strip()
    if len(value) >= 2 and value[0] == value[-1] == '"':
        value = value[1:-1].replace('\\"', '"')
    return value


def allowed_tools(frontmatter: str) -> list[str]:
    raw = scalar(frontmatter, "allowed-tools") or ""
    return [item.strip() for item in raw.split(",") if item.strip()]


def port_body(body: str) -> str:
    """Replace Claude-only path variables with the install-time token.

    Claude's root is the repository; the OpenCode token resolves to the skills
    directory (the parent of every skill). So `${CLAUDE_PLUGIN_ROOT}/skills/x`
    must become `@PLUGIN_ROOT@/x`, not `@PLUGIN_ROOT@/skills/x` — otherwise the
    installed paths gain a duplicated `skills/` segment and point at nothing.
    Longer form first, then the bare variable.
    """
    body = body.replace("${CLAUDE_PLUGIN_ROOT}/skills/", PLUGIN_ROOT_TOKEN + "/")
    return body.replace("${CLAUDE_PLUGIN_ROOT}", PLUGIN_ROOT_TOKEN)


def build_skill(src_dir: Path, dest_dir: Path) -> dict:
    shutil.copytree(
        src_dir,
        dest_dir,
        ignore=shutil.ignore_patterns("__pycache__", "*.pyc", ".DS_Store"),
    )
    skill_md = dest_dir / "SKILL.md"
    frontmatter, body = split_frontmatter(skill_md.read_text(encoding="utf-8"))
    if frontmatter is None:
        fail(f"missing frontmatter: {skill_md}")

    name = scalar(frontmatter, "name") or src_dir.name
    description = scalar(frontmatter, "description") or ""
    tools = allowed_tools(frontmatter)

    # A read-only skill is pure reference material -> never auto-advertised.
    autoinvoke = "" if tools != ["Read"] else "disable-model-invocation: true\n"
    header = f"---\nname: {name}\ndescription: {description}\n{autoinvoke}---"

    skill_md.write_text(header + "\n\n" + port_body(body), encoding="utf-8")
    return {
        "id": src_dir.name,
        "name": name,
        "description": description,
        "invocable": tools != ["Read"],
        "source_files": sorted(
            str(p.relative_to(dest_dir)) for p in dest_dir.rglob("*") if p.is_file()
        ),
    }


def build_agent(src_dir: Path, dest_dir: Path) -> dict:
    name = src_dir.name
    src_md = src_dir / f"{name}.md"
    if not src_md.is_file():
        fail(f"agent source missing: {src_md}")

    frontmatter, body = split_frontmatter(src_md.read_text(encoding="utf-8"))
    if frontmatter is None:
        fail(f"missing frontmatter: {src_md}")

    description = scalar(frontmatter, "description") or ""
    tools = allowed_tools(frontmatter)

    # Stages stay sequential: a pipeline agent never launches other agents.
    permissions = ['  - action: subagent\n    resource: "*"\n    effect: deny']
    if "Write" not in tools:
        # Read-only stages must not mutate the case folder.
        permissions.append('  - action: edit\n    resource: "*"\n    effect: deny')

    header = (
        "---\n"
        f"name: {name}\n"
        f"description: {description}\n"
        "mode: subagent\n"
        "permissions:\n" + "\n".join(permissions) + "\n"
        "---"
    )
    preamble = (
        f"> Plugin root: `{PLUGIN_ROOT_TOKEN}` (scripts: `{PLUGIN_ROOT_TOKEN}/_tax_drafting_base/`)\n"
        "> Load the `_drafting_common` skill for the shared discipline, "
        "`_tax_drafting_base` for the pleading skeleton, and the case-type skill "
        "named by the caller.\n\n"
    )
    dest_dir.mkdir(parents=True, exist_ok=True)
    (dest_dir / f"{name}.md").write_text(
        header + "\n\n" + preamble + port_body(body), encoding="utf-8"
    )
    return {
        "id": name,
        "description": description,
        "tools": tools,
        "read_only": "Write" not in tools,
    }


def build_index(pipeline_agents: list[dict], case_skills: list[dict], version: str) -> str:
    rows = [
        ("1", "reader", "`<case>/` + `laws/` + `case-config.md`", "`case-facts.md`"),
        ("2", "format", "`case-facts.md` + `case-config.md`", "`format-shell.md`"),
        ("3", "drafter", "`case-facts.md` + `format-shell.md`", "`draft-v1.md` + `.docx`"),
        ("4", "verifier", "`draft-v1.md` + `case-facts.md`", "`verification-report.md`"),
        ("5", "refiner", "`draft-v1.md` + `verification-report.md`", "`draft-v2.md` + `.docx`"),
        ("6", "overseer", "`draft-v2.docx`", "`opposing-notes.md` + `final-draft.docx`"),
    ]
    table = ["| Stage | Agent | Input | Output |", "| --- | --- | --- | --- |"]
    table += [f"| {s} | `{a}` | {i} | {o} |" for s, a, i, o in rows]

    skills_list = [
        f"- `{s['id']}` — {s['description']}" for s in case_skills
    ]

    return "\n".join(
        [
            "---",
            f"name: {INDEX_SKILL_ID}",
            "description: Indian direct-tax appellate drafting pipeline (OpenCode port of the "
            "Claude-compatible indian-tax-drafting plugin). Drafts CIT(A) Form 35, ITAT Form 36, "
            "High Court Section 260A, Form 10A registration, and Section 148A / 263 / 264 / 201 / "
            "270A / 144C replies through the six-agent pipeline (reader, format, drafter, verifier, "
            "refiner, overseer). Use for Indian income-tax appeals, objections, penalty or DRP "
            "replies, and trust registration applications.",
            "---",
            "",
            f"# indian-tax-drafting — pipeline entry point (v{version})",
            "",
            f"Plugin root: `{PLUGIN_ROOT_TOKEN}` — conversion scripts live in "
            "`_tax_drafting_base/`.",
            "",
            "## Pipeline",
            "",
            "Run the stages in order, one subagent per stage, and confirm each output file "
            "exists before advancing.",
            "",
            *table,
            "",
            "## Case-type skills",
            "",
            *skills_list,
            "",
            "## Producing .docx",
            "",
            "Every Markdown output gets a paired Word file using the shipped filed-style "
            "reference document:",
            "",
            "```bash",
            "itd-pair-docx draft-v1.md",
            "```",
            "",
            "The helper is cross-platform: a shell script on macOS/Linux and "
            "`itd-pair-docx.cmd` on Windows. It needs `pandoc` and `python-docx`; the "
            "installer reports whether they are present.",
            "",
            "If the helper is unavailable, call the pairer directly:",
            "",
            "```bash",
            f'python3 "{PLUGIN_ROOT_TOKEN}/_tax_drafting_base/pair_md_to_docx.py" draft-v1.md',
            "```",
            "",
            "On Windows use `py -3` instead of `python3`.",
            "",
            "## Mandatory discipline",
            "",
            "- Apply the `_drafting_common` privacy firewall before any cloud model call.",
            "- Output is an assistive draft. Every citation, statutory reference, fee, and "
            "limitation computation must be verified by a qualified practitioner before filing.",
            "",
            "Ported from https://github.com/Wolfgangrush/indian-tax-drafting (MIT).",
            "",
        ]
    )


def main() -> None:
    if not SKILLS_SRC.is_dir() or not AGENTS_SRC.is_dir():
        fail("run this script from a checkout of indian-tax-drafting")

    version = "0.1.0-alpha"
    meta = {}
    if PLUGIN_JSON.is_file():
        meta = json.loads(PLUGIN_JSON.read_text(encoding="utf-8"))
        version = meta.get("version", version)

    if DEST.exists():
        shutil.rmtree(DEST)
    (DEST / "skills").mkdir(parents=True)
    (DEST / "agents").mkdir(parents=True)

    skills = [
        build_skill(d, DEST / "skills" / d.name)
        for d in sorted(SKILLS_SRC.iterdir())
        if d.is_dir() and (d / "SKILL.md").is_file()
    ]

    # Claude stores each agent as agents/<name>/<name>.md; OpenCode wants a
    # flat agents/<name>.md. Flatten while porting.
    staging = DEST / ".agents-src"
    agents = [build_agent(d, staging) for d in sorted(AGENTS_SRC.iterdir()) if d.is_dir()]
    for agent_file in staging.glob("*.md"):
        shutil.move(str(agent_file), DEST / "agents" / agent_file.name)
    shutil.rmtree(staging)

    case_skills = [s for s in skills if not s["id"].startswith("_")]
    index_dir = DEST / "skills" / INDEX_SKILL_ID
    index_dir.mkdir(parents=True, exist_ok=True)
    (index_dir / "SKILL.md").write_text(
        build_index(agents, case_skills, version), encoding="utf-8"
    )
    skills.append(
        {
            "id": INDEX_SKILL_ID,
            "name": INDEX_SKILL_ID,
            "description": "Pipeline entry point for the Indian direct-tax drafting port.",
            "invocable": True,
            "source_files": ["SKILL.md"],
        }
    )

    license_dir = DEST / "license"
    license_dir.mkdir(parents=True, exist_ok=True)
    for doc in ("LICENSE", "NOTICE.md", "PRIVACY.md"):
        if (REPO / doc).is_file():
            shutil.copy2(REPO / doc, license_dir / doc)

    # The cross-platform pairer lives in scripts/ for development but ships
    # beside the other conversion helpers so Windows users get it too.
    pairer = REPO / "scripts" / "pair_md_to_docx.py"
    base_skill = DEST / "skills" / "_tax_drafting_base"
    if pairer.is_file() and base_skill.is_dir():
        shutil.copy2(pairer, base_skill / "pair_md_to_docx.py")
        for skill in skills:
            if skill["id"] == "_tax_drafting_base":
                skill["source_files"].append("pair_md_to_docx.py")
                skill["source_files"].sort()

    manifest = {
        "name": "indian-tax-drafting",
        "version": version,
        "generator": "scripts/build-opencode.py",
        "upstream": "https://github.com/Wolfgangrush/indian-tax-drafting",
        "upstream_license": "MIT",
        "license": "MIT",
        "modified": True,
        "modification_note": (
            "OpenCode port: frontmatter translated, agent files flattened, "
            "Claude-only path variables replaced by an install-time token, "
            "pipeline index skill added."
        ),
        "skills": skills,
        "agents": agents,
    }
    (DEST / "MANIFEST.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    print(f"Built {DEST.relative_to(REPO)}")
    print(f"  skills: {len(skills)}  agents: {len(agents)}  version: {version}")

    unresolved = [
        p for p in DEST.rglob("*.md") if "CLAUDE_PLUGIN_ROOT" in p.read_text(
            encoding="utf-8", errors="ignore"
        )
    ]
    if unresolved:
        fail("unresolved CLAUDE_PLUGIN_ROOT in: " + ", ".join(map(str, unresolved)))
    print("  no CLAUDE_PLUGIN_ROOT references remain")


if __name__ == "__main__":
    main()
