#!/usr/bin/env python3
# /// script
# requires-python = ">=3.11"
# dependencies = ["PyYAML>=6.0"]
# ///
"""Static health checks for skills under ./skills and manifests under ./third-party."""

from __future__ import annotations

import argparse
import json
import py_compile
import re
import sys
from pathlib import Path
from typing import Any

try:
    import yaml  # type: ignore[import-not-found]
except ImportError:
    yaml = None

ROOT = Path(__file__).resolve().parent.parent
SKILLS_DIR = ROOT / "skills"
THIRD_PARTY_DIR = ROOT / "third-party"

MAX_NAME_LEN = 64
MAX_DESC_LEN = 1024
WARN_DESC_MIN = 15
WARN_DESC_MAX = 500

NAME_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
SHA40_RE = re.compile(r"^[0-9a-f]{40}$")
LINK_RE = re.compile(r"\[[^\]]+\]\(([^)]+)\)")
HARDCODED_PATH_RE = re.compile(
    r"(?:[A-Za-z]:[/\\]Users[/\\]|/Users/[A-Za-z0-9._-]+/|/home/[A-Za-z0-9._-]+/)"
)
TOOL_LOCKIN_RE = re.compile(r"\b(?:Codex|WorkBuddy|Antigravity|Cursor)\b")
SKILL_REF_RE = re.compile(r"\$([a-z0-9]+(?:-[a-z0-9]+)*)")
TEXT_SCAN_EXTS = {".md", ".py", ".ps1", ".sh", ".yaml", ".yml", ".json", ".toml", ".txt"}

OVERRIDE_BEGIN = "<!-- agent-skills:overrides:begin -->"
OVERRIDE_END = "<!-- agent-skills:overrides:end -->"


def _fallback_parse_frontmatter_lines(fm_lines: list[str]) -> dict[str, Any]:
    data: dict[str, Any] = {}
    current_key: str | None = None
    buf: list[str] = []

    def flush() -> None:
        nonlocal current_key, buf
        if current_key is not None:
            data[current_key] = " ".join(part.strip() for part in buf if part.strip()).strip()
        current_key = None
        buf = []

    for raw in fm_lines:
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        if not raw.startswith((" ", "\t")) and ":" in raw:
            flush()
            key, val = raw.split(":", 1)
            current_key = key.strip()
            val = val.strip()
            if val in (">", ">-", "|", "|-"):
                buf = []
            else:
                buf = [val.strip("\"'")]
        elif current_key is not None:
            buf.append(raw.strip())
    flush()
    return data


def parse_frontmatter(
    text: str, *, require_yaml: bool = False
) -> tuple[dict[str, Any] | None, str, str | None]:
    """Return (frontmatter_dict, body, error_message)."""
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return None, "", "missing opening '---' YAML frontmatter delimiter"
    end_idx = None
    for idx in range(1, len(lines)):
        if lines[idx].strip() == "---":
            end_idx = idx
            break
    if end_idx is None:
        return None, "", "unclosed YAML frontmatter (missing closing '---')"

    fm_lines = lines[1:end_idx]
    fm_text = "\n".join(fm_lines)
    body = "\n".join(lines[end_idx + 1 :])

    if yaml is not None:
        try:
            loaded = yaml.safe_load(fm_text)
        except yaml.YAMLError as exc:
            return None, body, f"invalid YAML frontmatter ({exc})"
        if not isinstance(loaded, dict):
            return None, body, "YAML frontmatter must be a mapping"
        return loaded, body, None

    if require_yaml:
        return None, body, "PyYAML is required (--require-yaml) but not installed"
    return _fallback_parse_frontmatter_lines(fm_lines), body, None


def validate_skill_md_structure(
    skill_md: Path,
    *,
    label: str,
    expected_name: str | None = None,
    require_yaml: bool = False,
    check_warnings: bool = True,
) -> tuple[dict[str, Any] | None, str, list[str], list[str]]:
    """Validate SKILL.md UTF-8, frontmatter YAML, name/description limits, body, and markers."""
    errors: list[str] = []
    warnings: list[str] = []

    if not skill_md.is_file():
        errors.append(f"{label}: file not found")
        return None, "", errors, warnings

    try:
        text = skill_md.read_text(encoding="utf-8")
    except UnicodeDecodeError as exc:
        errors.append(f"{label}: invalid UTF-8 ({exc})")
        return None, "", errors, warnings

    fm, body, fm_err = parse_frontmatter(text, require_yaml=require_yaml)
    if fm_err is not None or fm is None:
        errors.append(f"{label}: {fm_err}")
        return None, "", errors, warnings

    raw_name = fm.get("name")
    raw_desc = fm.get("description")

    if not isinstance(raw_name, str) or not raw_name.strip():
        errors.append(f"{label}: missing or non-string frontmatter 'name'")
    else:
        name = raw_name.strip()
        if expected_name and name != expected_name:
            errors.append(f"{label}: frontmatter name '{name}' != expected '{expected_name}'")
        if len(name) > MAX_NAME_LEN:
            errors.append(f"{label}: name '{name}' exceeds {MAX_NAME_LEN} chars ({len(name)})")
        if not NAME_RE.match(name):
            errors.append(f"{label}: name '{name}' must be lowercase kebab-case")

    if not isinstance(raw_desc, str) or not raw_desc.strip():
        errors.append(f"{label}: missing or non-string frontmatter 'description'")
    else:
        desc = " ".join(raw_desc.split())
        if len(desc) > MAX_DESC_LEN:
            errors.append(
                f"{label}: description exceeds {MAX_DESC_LEN} chars ({len(desc)})"
            )
        elif check_warnings:
            if len(desc) < WARN_DESC_MIN:
                warnings.append(f"{label}: description looks too short ({len(desc)} chars)")
            elif len(desc) > WARN_DESC_MAX:
                warnings.append(
                    f"{label}: description is long ({len(desc)} chars); consider trimming"
                )

    if not body.strip():
        errors.append(f"{label}: empty instruction body")

    begin_count = text.count(OVERRIDE_BEGIN)
    end_count = text.count(OVERRIDE_END)
    if begin_count or end_count:
        if begin_count != 1 or end_count != 1 or text.index(OVERRIDE_BEGIN) > text.index(OVERRIDE_END):
            errors.append(
                f"{label}: malformed override markers (begin={begin_count}, end={end_count})"
            )

    return fm, body, errors, warnings


def display_rel(path: Path) -> str:
    try:
        return path.relative_to(ROOT).as_posix()
    except ValueError:
        return path.as_posix()


def lint_openai_yaml(
    skill_dir: Path, expected_name: str, *, require_yaml: bool = False
) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    yaml_path = skill_dir / "agents" / "openai.yaml"
    if not yaml_path.exists():
        return errors, warnings

    rel = display_rel(yaml_path)
    try:
        text = yaml_path.read_text(encoding="utf-8")
    except UnicodeDecodeError as exc:
        errors.append(f"{rel}: invalid UTF-8 ({exc})")
        return errors, warnings

    if yaml is not None:
        try:
            doc = yaml.safe_load(text)
        except yaml.YAMLError as exc:
            errors.append(f"{rel}: invalid YAML ({exc})")
            return errors, warnings
        if not isinstance(doc, dict):
            errors.append(f"{rel}: root must be a YAML mapping")
            return errors, warnings
        iface = doc.get("interface")
        if not isinstance(iface, dict):
            errors.append(f"{rel}: missing or invalid 'interface' mapping")
            return errors, warnings
        for required_key in ("display_name", "short_description"):
            val = iface.get(required_key)
            if not isinstance(val, str) or not val.strip():
                errors.append(f"{rel}: missing or empty 'interface.{required_key}'")
        default_prompt = iface.get("default_prompt")
        if isinstance(default_prompt, str):
            for ref in SKILL_REF_RE.findall(default_prompt):
                if ref != expected_name:
                    errors.append(
                        f"{rel}: interface.default_prompt references '${ref}', expected '${expected_name}'"
                    )
        return errors, warnings

    if require_yaml:
        errors.append(f"{rel}: PyYAML is required (--require-yaml) but not installed")
        return errors, warnings

    for required_key in ("display_name:", "short_description:"):
        if required_key not in text:
            errors.append(f"{rel}: missing required key '{required_key[:-1]}'")

    for lineno, line in enumerate(text.splitlines(), start=1):
        if "default_prompt:" in line:
            for ref in SKILL_REF_RE.findall(line):
                if ref != expected_name:
                    errors.append(
                        f"{rel}:{lineno}: default_prompt references '${ref}', expected '${expected_name}'"
                    )
    return errors, warnings


def lint_skill(
    skill_dir: Path,
    *,
    require_yaml: bool = False,
    check_tool_lockin: bool = True,
) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    skill_md = skill_dir / "SKILL.md"
    rel_dir = display_rel(skill_dir)

    fm, body, md_errs, md_warns = validate_skill_md_structure(
        skill_md,
        label=f"{rel_dir}/SKILL.md",
        expected_name=skill_dir.name,
        require_yaml=require_yaml,
        check_warnings=True,
    )
    errors.extend(md_errs)
    warnings.extend(md_warns)
    if fm is None:
        return errors, warnings

    text = skill_md.read_text(encoding="utf-8")

    for match in LINK_RE.finditer(body):
        target = match.group(1).strip()
        if target.startswith(("http://", "https://", "mailto:", "#")):
            continue
        clean_target = target.split("#", 1)[0]
        if clean_target and not (skill_dir / clean_target).exists():
            errors.append(f"{rel_dir}/SKILL.md: broken relative link '{target}'")

    if check_tool_lockin:
        for lineno, line in enumerate(text.splitlines(), start=1):
            if TOOL_LOCKIN_RE.search(line):
                warnings.append(
                    f"{rel_dir}/SKILL.md:{lineno}: tool-specific name detected ({TOOL_LOCKIN_RE.findall(line)})"
                )

    for file_path in sorted(skill_dir.rglob("*")):
        if not file_path.is_file():
            continue
        rel_file = display_rel(file_path)
        if file_path.suffix.lower() in TEXT_SCAN_EXTS:
            try:
                content = file_path.read_text(encoding="utf-8")
            except UnicodeDecodeError as exc:
                errors.append(f"{rel_file}: invalid UTF-8 ({exc})")
                continue
            for lineno, line in enumerate(content.splitlines(), start=1):
                if HARDCODED_PATH_RE.search(line):
                    errors.append(f"{rel_file}:{lineno}: hardcoded user home path detected")

        if file_path.suffix.lower() == ".py":
            try:
                py_compile.compile(str(file_path), doraise=True)
            except py_compile.PyCompileError as exc:
                errors.append(f"{rel_file}: syntax error ({exc.msg})")

    yaml_errs, yaml_warns = lint_openai_yaml(
        skill_dir, skill_dir.name, require_yaml=require_yaml
    )
    errors.extend(yaml_errs)
    warnings.extend(yaml_warns)

    return errors, warnings


def lint_third_party(tp_dir: Path) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    spec_path = tp_dir / "source.json"
    rel_dir = display_rel(tp_dir)

    if not spec_path.is_file():
        errors.append(f"{rel_dir}: missing source.json")
        return errors, warnings

    try:
        spec = json.loads(spec_path.read_text(encoding="utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        errors.append(f"{rel_dir}/source.json: invalid JSON ({exc})")
        return errors, warnings

    if not isinstance(spec, dict):
        errors.append(f"{rel_dir}/source.json: root must be a JSON object")
        return errors, warnings

    for key in ("name", "upstream", "version"):
        if not spec.get(key):
            errors.append(f"{rel_dir}/source.json: missing required field '{key}'")

    name = spec.get("name")
    if isinstance(name, str) and name:
        if name != tp_dir.name:
            errors.append(f"{rel_dir}/source.json: name '{name}' != directory name '{tp_dir.name}'")
        if len(name) > MAX_NAME_LEN:
            errors.append(f"{rel_dir}/source.json: name '{name}' exceeds {MAX_NAME_LEN} chars")
        if not NAME_RE.match(name):
            errors.append(f"{rel_dir}/source.json: name '{name}' must be lowercase kebab-case")

    version = str(spec.get("version") or "").strip()
    commit = str(spec.get("commit") or "").strip()
    if version == "latest":
        warnings.append(
            f"{rel_dir}/source.json: version is unpinned ('latest'); pin an explicit release tag and commit SHA"
        )
    else:
        if not commit:
            warnings.append(
                f"{rel_dir}/source.json: missing 'commit' SHA for pinned version '{version}'"
            )
        elif not SHA40_RE.match(commit):
            errors.append(
                f"{rel_dir}/source.json: 'commit' must be a 40-char lowercase hex SHA (got '{commit}')"
            )

    override_file = spec.get("override_file")
    override_anchor = spec.get("override_anchor")
    if override_file and not override_anchor:
        errors.append(f"{rel_dir}/source.json: override_file requires override_anchor")

    if override_file:
        ovr_path = tp_dir / override_file
        if not ovr_path.is_file():
            errors.append(f"{rel_dir}/source.json: override_file '{override_file}' not found")
        else:
            try:
                ovr_text = ovr_path.read_text(encoding="utf-8")
            except UnicodeDecodeError as exc:
                errors.append(f"{rel_dir}/{override_file}: invalid UTF-8 ({exc})")
                return errors, warnings

            ovr_lines = [ln for ln in ovr_text.splitlines() if ln.strip()]
            if not ovr_lines:
                errors.append(f"{rel_dir}/{override_file}: override file is empty")
            else:
                first_line = ovr_lines[0].strip()
                if not first_line.startswith("## "):
                    errors.append(
                        f"{rel_dir}/{override_file}: first non-empty line must be a '## ' heading"
                    )
                elif sum(1 for ln in ovr_lines if ln.strip() == first_line) > 1:
                    errors.append(
                        f"{rel_dir}/{override_file}: duplicate top heading '{first_line}'"
                    )

            for lineno, line in enumerate(ovr_text.splitlines(), start=1):
                if HARDCODED_PATH_RE.search(line):
                    errors.append(
                        f"{rel_dir}/{override_file}:{lineno}: hardcoded user home path detected"
                    )

    return errors, warnings


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Lint skills under skills/ and manifests under third-party/."
    )
    parser.add_argument(
        "--skill-md",
        type=Path,
        help="Validate a single SKILL.md file (frontmatter YAML, limits, markers) and exit.",
    )
    parser.add_argument(
        "--expect-name",
        type=str,
        help="Expected frontmatter 'name' when using --skill-md.",
    )
    parser.add_argument(
        "--path",
        type=Path,
        action="append",
        help="Lint one or more explicit skill directories instead of scanning the repo.",
    )
    parser.add_argument(
        "--skip-tool-lockin",
        action="store_true",
        help="Skip tool-specific name warnings (useful when linting third-party vendor skills).",
    )
    parser.add_argument(
        "--require-yaml",
        action="store_true",
        help="Fail if PyYAML is not available instead of falling back to the built-in parser.",
    )
    return parser


def report_and_exit(summary: str, errors: list[str], warnings: list[str]) -> int:
    print(summary)
    for w in warnings:
        print(f"WARN:  {w}")
    for e in errors:
        print(f"ERROR: {e}")

    if errors:
        print(f"FAILED with {len(errors)} error(s) and {len(warnings)} warning(s).")
        return 1

    print(f"OK ({len(warnings)} warning(s)).")
    return 0


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)

    all_errors: list[str] = []
    all_warnings: list[str] = []

    if yaml is None and not args.require_yaml:
        all_warnings.append(
            "PyYAML not installed; falling back to minimal frontmatter parser "
            "(run via 'uv run --no-project --script scripts/lint_skills.py' for full YAML validation)."
        )

    if args.skill_md is not None:
        _, _, errs, warns = validate_skill_md_structure(
            args.skill_md,
            label=display_rel(args.skill_md),
            expected_name=args.expect_name,
            require_yaml=args.require_yaml,
            check_warnings=False,
        )
        all_errors.extend(errs)
        all_warnings.extend(warns)
        return report_and_exit(
            f"Validated SKILL.md: {display_rel(args.skill_md)}",
            all_errors,
            all_warnings,
        )

    if args.path:
        for skill_dir in args.path:
            errs, warns = lint_skill(
                skill_dir.resolve(),
                require_yaml=args.require_yaml,
                check_tool_lockin=not args.skip_tool_lockin,
            )
            all_errors.extend(errs)
            all_warnings.extend(warns)
        return report_and_exit(
            f"Checked {len(args.path)} skill directory(ies).",
            all_errors,
            all_warnings,
        )

    if not SKILLS_DIR.is_dir():
        print(f"ERROR: skills directory not found: {SKILLS_DIR}", file=sys.stderr)
        return 1

    skill_dirs = sorted(
        p for p in SKILLS_DIR.iterdir() if p.is_dir() and not p.name.startswith(".")
    )
    if not skill_dirs:
        print("ERROR: no skills found under skills/", file=sys.stderr)
        return 1

    tp_dirs = (
        sorted(p for p in THIRD_PARTY_DIR.iterdir() if p.is_dir() and not p.name.startswith("."))
        if THIRD_PARTY_DIR.is_dir()
        else []
    )

    seen_names: dict[str, str] = {}
    for skill_dir in skill_dirs:
        seen_names[skill_dir.name] = f"skills/{skill_dir.name}"
        errs, warns = lint_skill(
            skill_dir,
            require_yaml=args.require_yaml,
            check_tool_lockin=not args.skip_tool_lockin,
        )
        all_errors.extend(errs)
        all_warnings.extend(warns)

    for tp_dir in tp_dirs:
        if tp_dir.name in seen_names:
            all_errors.append(
                f"duplicate skill name '{tp_dir.name}' in both '{seen_names[tp_dir.name]}' and 'third-party/{tp_dir.name}'"
            )
        else:
            seen_names[tp_dir.name] = f"third-party/{tp_dir.name}"
        errs, warns = lint_third_party(tp_dir)
        all_errors.extend(errs)
        all_warnings.extend(warns)

    return report_and_exit(
        f"Checked {len(skill_dirs)} skill(s) under skills/ and {len(tp_dirs)} manifest(s) under third-party/.",
        all_errors,
        all_warnings,
    )


if __name__ == "__main__":
    raise SystemExit(main())
