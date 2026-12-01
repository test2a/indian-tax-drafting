"""Cross-platform pairer: render a Markdown artifact to a filed-style .docx.

Python equivalent of ``skills/_tax_drafting_base/pair_md_to_docx.sh`` so the
pipeline also works on Windows (no bash required).

Usage:
    python scripts/pair_md_to_docx.py <input.md> [<reference.docx>] [<output.docx>]

Steps:
    1. pandoc INPUT -o OUTPUT --reference-doc=REF --from=markdown+pipe_tables+raw_tex
    2. force table column widths via the sibling ``fix_docx_tables`` module

The script is developed in ``scripts/`` but ships next to ``reference.docx``
and ``fix_docx_tables.py`` in ``skills/_tax_drafting_base/``; both locations
are tried automatically. Requires pandoc (or the pypandoc binary fallback)
and python-docx for the table fix.
"""
import importlib.util
import os
import runpy
import shutil
import subprocess
import sys
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
BASE_SKILL_DIR = SCRIPT_DIR.parent / "skills" / "_tax_drafting_base"

PANDOC_ARGS_PREFIX = ["--from=markdown+pipe_tables+raw_tex"]

PANDOC_INSTALL_HELP = """\
Install pandoc, then re-run this command.

  Windows (winget):    winget install JohnMacFarlane.Pandoc
  macOS (Homebrew):    brew install pandoc
  Debian/Ubuntu:       sudo apt-get install pandoc
  Fedora/RHEL:         sudo dnf install pandoc
  Arch:                sudo pacman -S pandoc
  Any OS (pip):        python3 -m pip install --user pypandoc_binary
  Or set PANDOC=/full/path/to/pandoc in the environment."""


def _candidate_dirs(reference_arg):
    """Directories to search for fix_docx_tables.py / reference.docx.

    Order: script directory, then ../skills/_tax_drafting_base, then the
    directory of an explicitly supplied reference.docx.
    """
    dirs = [SCRIPT_DIR, BASE_SKILL_DIR]
    if reference_arg:
        dirs.append(Path(reference_arg).expanduser().resolve().parent)
    # De-duplicate while preserving order.
    seen = set()
    unique = []
    for path in dirs:
        key = str(path)
        if key not in seen:
            seen.add(key)
            unique.append(path)
    return unique


def resolve_helpers(reference_arg):
    """Return (helper_dir, fix_module_path).

    ``helper_dir`` is the first candidate containing fix_docx_tables.py so the
    default reference.docx sits beside it; ``fix_module_path`` is that file
    (or None when no candidate has it).
    """
    for directory in _candidate_dirs(reference_arg):
        module_path = directory / "fix_docx_tables.py"
        if module_path.is_file():
            return directory, module_path
    return SCRIPT_DIR, None


def find_pandoc():
    """Locate pandoc: PANDOC env var, PATH, then pypandoc."""
    env_pandoc = os.environ.get("PANDOC", "").strip()
    if env_pandoc:
        candidate = Path(env_pandoc).expanduser()
        if candidate.is_file():
            return str(candidate)
        found = shutil.which(env_pandoc)
        if found:
            return found
        print(
            f"ERROR: PANDOC is set to '{env_pandoc}' but no executable was found there.",
            file=sys.stderr,
        )
        print(PANDOC_INSTALL_HELP, file=sys.stderr)
        return None

    found = shutil.which("pandoc")
    if found:
        return found

    try:
        import pypandoc  # optional dependency
    except ImportError:
        pypandoc = None
    if pypandoc is not None:
        try:
            path = pypandoc.get_pandoc_path()
        except Exception:
            path = None
        if path:
            return str(path)

    print("ERROR: pandoc not found on PATH.", file=sys.stderr)
    print(PANDOC_INSTALL_HELP, file=sys.stderr)
    return None


def default_output_path(input_path):
    """Replace a trailing .md with .docx, else append .docx (bash parity)."""
    text = str(input_path)
    if text.lower().endswith(".md"):
        return Path(text[:-3] + ".docx")
    return Path(text + ".docx")


def run_pandoc(pandoc, input_md, reference_docx, output_docx):
    """Convert Markdown to .docx; raise RuntimeError with pandoc's stderr."""
    output_docx.parent.mkdir(parents=True, exist_ok=True)
    command = [
        pandoc,
        str(input_md),
        "-o",
        str(output_docx),
        f"--reference-doc={reference_docx}",
        *PANDOC_ARGS_PREFIX,
    ]
    try:
        subprocess.run(
            command,
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
    except FileNotFoundError as exc:
        raise RuntimeError(
            f"could not execute pandoc at '{pandoc}': {exc}\n{PANDOC_INSTALL_HELP}"
        ) from exc
    except subprocess.CalledProcessError as exc:
        stderr = (exc.stderr or "").strip()
        stdout = (exc.stdout or "").strip()
        detail = stderr or stdout or "(no output)"
        raise RuntimeError(
            f"pandoc failed with exit code {exc.returncode}:\n{detail}"
        ) from exc


def load_fix_module(module_path):
    """Import fix_docx_tables.py by path without polluting sys.path."""
    if module_path is None:
        return None
    spec = importlib.util.spec_from_file_location(
        "fix_docx_tables", str(module_path)
    )
    if spec is None or spec.loader is None:
        return None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def apply_table_fix(module_path, output_docx):
    """Run the table-width fix in-process; fall back to runpy for main() only."""
    module = load_fix_module(module_path)
    if module is None:
        print(
            "WARNING: fix_docx_tables.py was not found; table widths were not fixed.",
            file=sys.stderr,
        )
        return

    fix_table = getattr(module, "fix_table", None)
    if callable(fix_table):
        try:
            from docx import Document
        except ImportError:
            print(
                "ERROR: python-docx is required for the table fix. "
                "Install it with: python3 -m pip install --user python-docx",
                file=sys.stderr,
            )
            raise SystemExit(4)
        doc = Document(str(output_docx))
        table_count = len(doc.tables)
        for table in doc.tables:
            fix_table(table)
        doc.save(str(output_docx))
        print(f"OK · fixed {table_count} table(s) in {output_docx}")
        return

    # Fallback for a helper that only exposes main(): run it as a script.
    saved_argv = sys.argv
    sys.argv = [str(module_path), str(output_docx)]
    try:
        runpy.run_path(str(module_path), run_name="__main__")
    except SystemExit as exc:
        if exc.code not in (None, 0):
            raise
    finally:
        sys.argv = saved_argv


def main(argv=None):
    args = list(sys.argv[1:] if argv is None else argv)

    usage = "Usage: pair_md_to_docx.py <input.md> [<reference.docx>] [<output.docx>]"

    if not args:
        print(usage, file=sys.stderr)
        return 1

    if len(args) == 1 and args[0] in ("-h", "--help", "/?"):
        print(usage)
        print()
        print("Converts a Markdown draft to a filed-style .docx using the shipped")
        print("reference.docx, then applies the table-width fix. Requires pandoc")
        print("and python-docx. On Windows use: py -3 pair_md_to_docx.py ...")
        return 0

    input_md = Path(args[0]).expanduser()
    reference_arg = args[1] if len(args) > 1 else ""
    output_arg = args[2] if len(args) > 2 else ""

    helper_dir, module_path = resolve_helpers(reference_arg)

    if reference_arg:
        reference_docx = Path(reference_arg).expanduser()
    else:
        reference_docx = helper_dir / "reference.docx"

    if output_arg:
        output_docx = Path(output_arg).expanduser()
    else:
        output_docx = default_output_path(input_md)

    if not reference_docx.is_file():
        print(f"ERROR: reference.docx not found at {reference_docx}", file=sys.stderr)
        return 2

    if not input_md.is_file():
        print(f"ERROR: input markdown not found at {input_md}", file=sys.stderr)
        return 2

    pandoc = find_pandoc()
    if pandoc is None:
        return 3

    try:
        run_pandoc(pandoc, input_md, reference_docx, output_docx)
    except RuntimeError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 3

    apply_table_fix(module_path, output_docx)

    print(f"OK · paired {input_md} -> {output_docx}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
