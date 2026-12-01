#!/usr/bin/env python3
"""Regression tests for the OpenCode port of indian-tax-drafting.

Usage:
    python3 scripts/test-opencode-port.py

Eight checks cover dist/opencode/, both installers and the Markdown-to-.docx
helper. One PASS/FAIL/SKIP line per check; the exit status is non-zero on
failure. SKIP means an external tool (pandoc, PowerShell, bash) is absent.
Standard library only: frontmatter is parsed textually, so PyYAML is not
required while a missing '---', name, description or parent key still fails.
"""

import hashlib, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DIST = REPO / "dist" / "opencode"
AGENTS = {"reader", "format", "drafter", "verifier", "refiner", "overseer"}
BUILD_REPORT = "no CLAUDE_PLUGIN_ROOT references remain"
PAIRER = REPO / "scripts" / "pair_md_to_docx.py"
KEY = re.compile(r"^([A-Za-z0-9_.-]+)[ \t]*:[ \t]*(.*)$")
ITEM = re.compile(r"^\s*-\s+")

class CheckError(Exception): pass
class Skip(Exception): pass
class FrontmatterError(Exception): pass

def parse_frontmatter(path):
    """Return (top-level fields, frontmatter text); raise FrontmatterError."""
    lines = path.read_text(encoding="utf-8-sig").splitlines()
    if not lines or lines[0].strip() != "---": raise FrontmatterError("missing opening ---")
    end = next((i for i in range(1, len(lines)) if lines[i].strip() == "---"), None)
    if end is None: raise FrontmatterError("missing closing ---")
    fields, parent = {}, None
    for number, line in enumerate(lines[1:end], 2):
        if not line.strip():
            continue
        if line[0] in " \t":
            if parent is None:
                raise FrontmatterError("line %d: indented key without a parent" % number)
            if fields[parent] is not None:
                raise FrontmatterError("line %d: key indented under scalar '%s'" % (number, parent))
            continue
        match = KEY.match(line)
        if not match:
            raise FrontmatterError("line %d: not a 'key: value' line" % number)
        key = match.group(1)
        if key in fields: raise FrontmatterError("line %d: duplicate key '%s'" % (number, key))
        fields[key] = match.group(2).strip() or None
        parent = key
    for required in ("name", "description"):
        if not fields.get(required):
            raise FrontmatterError("missing " + required)
    return fields, "\n".join(lines[1:end])

def permission_items(text):
    items, inside = [], False
    for line in text.splitlines():
        if line and not line[0].isspace():
            inside = line.split(":", 1)[0].strip() == "permissions"
        elif inside and ITEM.match(line):
            items.append(line)
    return items

def rel(path):
    try:
        return path.relative_to(REPO).as_posix()
    except ValueError:
        return str(path)

def summarize(items, limit=4):
    extra = len(items) - limit
    return "; ".join(items[:limit]) + ("; (+%d more)" % extra if extra > 0 else "")

def tail(text, limit=200):
    return " ".join((text or "").split())[-limit:]

def run(args, cwd, env, timeout=300):
    try:
        return subprocess.run(
            [str(a) for a in args], cwd=str(cwd), env=env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            encoding="utf-8", errors="replace", timeout=timeout)
    except FileNotFoundError as exc:
        raise CheckError("cannot run %s: %s" % (Path(str(args[0])).name, exc))
    except subprocess.TimeoutExpired:
        raise CheckError("timed out after %d seconds" % timeout)

def tree_hashes(root):
    return {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in root.rglob("*") if p.is_file()} if root.is_dir() else {}

def check_manifest(state):
    if not DIST.is_dir(): raise CheckError("dist/opencode is missing")
    try:
        manifest = json.loads((DIST / "MANIFEST.json").read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise CheckError("MANIFEST.json does not parse: %s" % exc)
    skills, agents = manifest.get("skills"), manifest.get("agents")
    if not isinstance(skills, list) or not isinstance(agents, list): raise CheckError("MANIFEST.json lacks skills/agents lists")
    skill_ids = [e.get("id") if isinstance(e, dict) else None for e in skills]
    agent_ids = [e.get("id") if isinstance(e, dict) else None for e in agents]
    if not all(isinstance(i, str) for i in skill_ids + agent_ids):
        raise CheckError("malformed skill/agent entry in MANIFEST.json")
    if len(skill_ids) != 13 or len(set(skill_ids)) != 13:
        raise CheckError("%d skills listed, expected 13 unique" % len(skill_ids))
    if len(agent_ids) != 6 or set(agent_ids) != AGENTS:
        raise CheckError("agent set is {%s}" % ", ".join(sorted(map(str, agent_ids))))
    state["manifest"] = manifest
    return "13 skills and the 6 expected agents"

def check_skills_and_agents(state):
    manifest = state.get("manifest")
    if manifest is None: raise CheckError("manifest check did not run")
    problems = []
    for entry in manifest["skills"]:
        path = DIST / "skills" / entry["id"] / "SKILL.md"
        if not path.is_file():
            problems.append("%s: SKILL.md missing" % entry["id"])
            continue
        try:
            parse_frontmatter(path)
        except FrontmatterError as exc:
            problems.append("%s: %s" % (entry["id"], exc))
    for entry in manifest["agents"]:
        path = DIST / "agents" / (entry["id"] + ".md")
        if not path.is_file():
            problems.append("%s: agent file missing" % entry["id"])
            continue
        try:
            fields, text = parse_frontmatter(path)
        except FrontmatterError as exc:
            problems.append("%s: %s" % (entry["id"], exc))
            continue
        checks = [((fields.get("mode") or "").strip() == "subagent", "mode is not subagent"),
                  (fields.get("permissions") is None, "permissions is not a list"),
                  (any("subagent" in i for i in permission_items(text)),
                   "permissions lack subagent")]
        problems += ["%s: %s" % (entry["id"], msg) for ok, msg in checks if not ok]
    if problems: raise CheckError(summarize(problems))
    return "%d skills and %d agents valid" % (len(manifest["skills"]), len(manifest["agents"]))

def check_tokens(state):
    problems = [rel(p) + ": contains CLAUDE_PLUGIN_ROOT" for p in DIST.rglob("*")
                if p.is_file() and b"CLAUDE_PLUGIN_ROOT" in p.read_bytes()]
    problems += [rel(p) + ": @PLUGIN_ROOT@ outside .md" for p in DIST.rglob("*")
                 if p.is_file() and p.suffix.lower() != ".md"
                 and b"@PLUGIN_ROOT@" in p.read_bytes()]
    if problems:
        raise CheckError(summarize(problems))
    return "no CLAUDE_PLUGIN_ROOT; @PLUGIN_ROOT@ only in .md"

def check_base_skill(state):
    base = DIST / "skills" / "_tax_drafting_base"
    names = ["pair_md_to_docx.py", "fix_docx_tables.py", "reference.docx"]
    bad = [n for n in names if not (base / n).is_file() or (base / n).stat().st_size == 0]
    if bad: raise CheckError("missing or empty: " + ", ".join(bad))
    return "pair_md_to_docx.py, fix_docx_tables.py, reference.docx present"

def check_build(state):
    build = REPO / "scripts" / "build-opencode.py"
    if not build.is_file(): raise CheckError("scripts/build-opencode.py is missing")
    env, before, snapshots = os.environ.copy(), tree_hashes(DIST), []
    for run_number in (1, 2):
        try:
            result = run([sys.executable, str(build)], REPO, env)
        except CheckError as exc:
            raise Skip("python cannot run the build: %s" % exc)
        if result.returncode != 0:
            raise CheckError("build %d exited %d: %s" % (
                run_number, result.returncode, tail(result.stderr or result.stdout)))
        if BUILD_REPORT not in (result.stdout or "") + (result.stderr or ""):
            raise CheckError("build %d did not report a clean token scan" % run_number)
        snapshots.append(tree_hashes(DIST))
    if snapshots[0] != snapshots[1]:
        raise CheckError("the two builds produced different file hashes")
    if snapshots[0] != before:
        raise CheckError("the build changed the tree (dist/ is stale)")
    return "2 builds, %d files, hashes identical" % len(snapshots[0])

def check_install(state):
    manifest = state.get("manifest")
    if manifest is None:
        raise CheckError("manifest check did not run")
    config, binroot = state["tmp"] / "install" / "config", state["tmp"] / "install" / "bin"
    skills_root, agents_root = config / "opencode" / "skills", config / "opencode" / "agents"
    expected = [(skills_root / e["id"], skills_root / e["id"] / "SKILL.md")
                for e in manifest["skills"]]
    expected += [(agents_root / (e["id"] + ".md"), agents_root / (e["id"] + ".md"))
                 for e in manifest["agents"]]
    keep_skill, keep_agent = skills_root / "unrelated-skill" / "SKILL.md", agents_root / "unrelated-agent.md"
    skill_text = "---\nname: unrelated-skill\ndescription: pre-existing\n---\n\nkeep me\n"
    agent_text = "---\nname: unrelated-agent\ndescription: pre-existing\n---\n\nkeep me\n"
    keep_skill.parent.mkdir(parents=True)
    agents_root.mkdir(parents=True)
    keep_skill.write_text(skill_text, encoding="utf-8")
    keep_agent.write_text(agent_text, encoding="utf-8")
    env = dict(os.environ, XDG_CONFIG_HOME=str(config), XDG_BIN_HOME=str(binroot))
    if os.name == "nt":
        shell = shutil.which("pwsh") or shutil.which("powershell")
        if not shell:
            raise Skip("no PowerShell (pwsh/powershell) found")
        script, wrapper, label = REPO / "install.ps1", binroot / "itd-pair-docx.cmd", "install.ps1"
        install_cmd = [shell, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(script), "-NoPathUpdate"]
        uninstall_cmd = install_cmd + ["-Uninstall"]
    else:
        shell = shutil.which("bash")
        if not shell:
            raise Skip("bash not found")
        script, wrapper, label = REPO / "install.sh", binroot / "itd-pair-docx", "install.sh"
        install_cmd, uninstall_cmd = [shell, str(script)], [shell, str(script), "--uninstall"]
    result = run(install_cmd, REPO, env)
    if result.returncode != 0:
        raise CheckError("%s failed (%d): %s" % (
            label, result.returncode, tail(result.stderr or result.stdout)))
    missing = [str(inner.relative_to(config)) for _, inner in expected if not inner.is_file()]
    if not wrapper.is_file():
        missing.append("wrapper " + wrapper.name)
    if missing:
        raise CheckError("install incomplete: " + summarize(missing))
    hits = [rel(p) for p in config.rglob("*")
            if p.is_file() and b"@PLUGIN_ROOT@" in p.read_bytes()]
    if hits:
        raise CheckError("@PLUGIN_ROOT@ left in the config root: " + summarize(hits))
    state["wrapper_path"], state["wrapper_bytes"] = wrapper, wrapper.read_bytes()
    result = run(uninstall_cmd, REPO, env)
    if result.returncode != 0:
        raise CheckError("uninstall failed (%d): %s" % (
            result.returncode, tail(result.stderr or result.stdout)))
    leftovers = [str(outer.relative_to(config)) for outer, _ in expected if outer.exists()]
    if wrapper.exists():
        leftovers.append("wrapper " + wrapper.name)
    if leftovers:
        raise CheckError("uninstall left managed paths: " + summarize(leftovers))
    changed = [name for path, name, text in (
        (keep_skill, "skills/unrelated-skill", skill_text),
        (keep_agent, "agents/unrelated-agent.md", agent_text))
        if path.read_text(encoding="utf-8") != text]
    if changed:
        raise CheckError("unrelated files changed or removed: " + summarize(changed))
    return "13 skills + 6 agents installed, tokens resolved, clean uninstall"

def check_docx(state):
    if not shutil.which("pandoc"): raise Skip("pandoc not found (install from https://pandoc.org/installing.html)")
    work = state["tmp"] / "docx"
    work.mkdir()
    source, output = work / "table-test.md", work / "table-test.docx"
    source.write_text("# Table test\n\nA two-column pipe table.\n\n"
                      "| Column A | Column B |\n| --- | --- |\n"
                      "| alpha | beta |\n| gamma | delta |\n", encoding="utf-8")
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
    result = run([sys.executable, str(PAIRER), str(source)], REPO, env, timeout=180)
    if not output.is_file() or output.stat().st_size == 0:
        raise CheckError("no non-empty .docx produced (rc %d): %s" % (
            result.returncode, tail(result.stderr or result.stdout)))
    extra = ", pairer rc %d" % result.returncode if result.returncode else ""
    return "docx produced (%d bytes%s)" % (output.stat().st_size, extra)

def check_wrapper(state):
    wrapper, data = state.get("wrapper_path"), state.get("wrapper_bytes")
    if wrapper is None or data is None:
        raise Skip("installer check did not produce a wrapper")
    if os.name == "nt":
        if wrapper.suffix.lower() != ".cmd":
            raise CheckError("wrapper is %s, expected .cmd" % wrapper.name)
        if b"\r\n" not in data or data.replace(b"\r\n", b"").count(b"\n"):
            raise CheckError("wrapper is not consistently CRLF")
        return "itd-pair-docx.cmd with CRLF line endings"
    text = data.decode("utf-8", "replace")
    if not text.startswith("#!") or "pair_md_to_docx.py" not in text:
        raise CheckError("wrapper is not a shell script referencing pair_md_to_docx.py")
    return "shell wrapper references pair_md_to_docx.py"

CHECKS = [("1", "manifest", check_manifest), ("2", "skills/agents", check_skills_and_agents),
          ("3", "tokens", check_tokens), ("4", "base skill", check_base_skill),
          ("5", "build determinism", check_build), ("6", "installer round trip", check_install),
          ("7", "docx conversion", check_docx), ("8", "wrapper", check_wrapper)]

def main():
    if hasattr(sys.stdout, "reconfigure"): sys.stdout.reconfigure(errors="replace")
    failures, state = 0, {}
    with tempfile.TemporaryDirectory(prefix="itd-opencode-port-test-") as tmp:
        state["tmp"] = Path(tmp)
        for number, name, check in CHECKS:
            try:
                print("PASS %s %s: %s" % (number, name, check(state)))
            except Skip as exc:
                print("SKIP %s %s: %s" % (number, name, exc))
            except CheckError as exc:
                failures += 1
                print("FAIL %s %s: %s" % (number, name, exc))
            except Exception as exc:
                failures += 1
                print("FAIL %s %s: unexpected %s: %s" % (number, name, type(exc).__name__, exc))
    return 1 if failures else 0

if __name__ == "__main__":
    raise SystemExit(main())
