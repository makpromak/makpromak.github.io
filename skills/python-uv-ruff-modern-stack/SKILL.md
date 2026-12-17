---
name: "python-uv-ruff-modern-stack"
description: "Use when creating, packaging, or modernizing Python 3.12+ services, scripts, or libraries. Enforces uv lockfiles, PEP 723 inline script dependencies, ruff lint/format rules, strict pyright/mypy typing, slots dataclasses, and safe pathlib I/O."
version: "1.0.0"
category: "10-architecture-dx-oss"
tags: ["python", "uv", "ruff", "pep-723", "pyright", "modern-python"]
globs: ["**/*.py", "**/pyproject.toml", "**/uv.lock"]
---

# Modern Python 3.12+ Engineering with `uv`, `ruff` & Strict Typing

## When to Activate
Activate this skill when bootstrapping Python 3.12+ repositories, writing standalone automation scripts, migrating legacy `pip`/` virtualenv`/`Poetry`/`flake8`/`black`/`isort` setups, or hardening Python type safety and resource management.

## Why Default LLM Output Fails
1. **Legacy `pip install` & unpinned `requirements.txt` rot:** LLMs still emit `python -m venv venv && source venv/bin/activate && pip install requests`, drifting across machines without cross-platform cryptographic lockfiles (`uv.lock`).
2. **Global pollution for single-file scripts:** Writing standalone helper scripts that require manual virtualenvs instead of declaring inline **PEP 723** `# /// script` dependencies executed atomically via `uv run script.py`.
3. **Fragmented, slow linter chains:** Installing 5 overlapping tools (`black`, `isort`, `flake8`, `autoflake`, `pyupgrade`) that conflict on line length instead of one unified sub-50ms `ruff` config in `pyproject.toml`.
4. **Untyped `dict[str, Any]` & unsafe `os.path` I/O:** Passing mutable untyped dicts around, omitting `encoding="utf-8"` on `open()`, using `os.path.join` strings, and catching bare `except Exception:` without exception chaining.

## Production Patterns

### 1. Unified `pyproject.toml` (`uv` + `ruff` + Strict `pyright`)
Consolidate dependencies, lockfile groups, linting, formatting, and strict static analysis into a single standards-compliant `pyproject.toml`. Install and verify reproducibly with `uv sync --frozen`.

```toml
[project]
name = "acme-indexer"
version = "1.0.0"
description = "Deterministic document ingestion worker"
readme = "README.md"
requires-python = ">=3.12"
dependencies = [
  "httpx>=0.28.1,<1.0.0",
  "pydantic>=2.10.0,<3.0.0",
]

[dependency-groups]
dev = [
  "pytest>=8.3.4",
  "pytest-asyncio>=0.25.0",
  "ruff>=0.9.6",
  "pyright>=1.1.394",
]

[build-system]
requires = ["hatchling"]
build-backend = "hatchling.build"

[tool.ruff]
target-version = "py312"
line-length = 100

[tool.ruff.lint]
select = ["E", "F", "W", "I", "B", "UP", "SIM", "ASYNC", "S", "RUF", "PT", "PTH"]
ignore = ["S101"] # allow assert in pytest suites

[tool.ruff.format]
quote-style = "double"
indent-style = "space"

[tool.pyright]
pythonVersion = "3.12"
typeCheckingMode = "strict"
reportMissingTypeStubs = false
reportUnnecessaryTypeIgnoreComment = true
```

### 2. Self-Bootstrapping PEP 723 Script with `slots=True`, `Path` & Context-Managed Async I/O
For single-file CLI utilities and data pipelines, embed PEP 723 metadata at the top of the file so `uv run tools/fetch_manifest.py` resolves isolated dependencies in milliseconds with zero manual virtualenv setup.

```python
#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "httpx>=0.28.1",
# ]
# ///
from __future__ import annotations

import asyncio
import json
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Final

import httpx

DEFAULT_TIMEOUT: Final[httpx.Timeout] = httpx.Timeout(10.0, connect=3.0)


class ManifestFetchError(RuntimeError):
    """Raised when an upstream manifest cannot be retrieved or decoded."""


@dataclass(frozen=True, slots=True)
class RepoSnapshot:
    full_name: str
    stars: int
    default_branch: str


async def fetch_repo_snapshot(client: httpx.AsyncClient, repo: str) -> RepoSnapshot:
    url = f"https://api.github.com/repos/{repo}"
    try:
        resp = await client.get(url)
        resp.raise_for_status()
        payload = resp.json()
    except (httpx.HTTPError, ValueError) as exc:
        raise ManifestFetchError(f"Failed fetching metadata for {repo}") from exc

    return RepoSnapshot(
        full_name=str(payload["full_name"]),
        stars=int(payload["stargazers_count"]),
        default_branch=str(payload["default_branch"]),
    )


async def write_snapshots(repos: list[str], out_file: Path) -> None:
    out_file.parent.mkdir(parents=True, exist_ok=True)
    headers = {"Accept": "application/vnd.github+json", "User-Agent": "acme-manifest/1.0"}
    async with httpx.AsyncClient(timeout=DEFAULT_TIMEOUT, headers=headers) as client:
        snapshots = await asyncio.gather(*(fetch_repo_snapshot(client, r) for r in repos))

    serialized = json.dumps([asdict(s) for s in snapshots], indent=2) + "\n"
    out_file.write_text(serialized, encoding="utf-8")


if __name__ == "__main__":
    asyncio.run(write_snapshots(["astral-sh/uv", "astral-sh/ruff"], Path("out/repos.json")))
```

## Hard Rules (NEVER)
- **NEVER** run raw `pip install` into system Python or suggest `requirements.txt` without `uv.lock`; manage packages exclusively with `uv add`, `uv sync --frozen`, and `uv run`.
- **NEVER** use mutable default arguments (`def run(items: list[str] = []):`); use `None` sentinel defaults or `field(default_factory=list)`.
- **NEVER** call `requests.get()` without an explicit `timeout=` or block an `async def` coroutine with synchronous `requests` / `time.sleep()`; use `httpx.AsyncClient` and `asyncio.sleep()`.
- **NEVER** concatenate filesystem paths with `+` or `os.path.join` (`PTH` rule set) or read/write text files without explicit `encoding="utf-8"`.
- **NEVER** swallow exceptions silently (`except Exception: pass`) or re-raise new domain errors without `raise CustomError(...) from exc`.

## Verification Gate
1. Run `uv lock --check` (or `uv sync --frozen`) to verify `pyproject.toml` and `uv.lock` are 100% synchronized.
2. Execute `uv run ruff check . && uv run ruff format --check .` and confirm zero lint or formatting violations.
3. Execute `uv run pyright` (or `uv run mypy --strict src`) and `uv run pytest` with zero errors.

> Part of [Makary Pro — 50 Production AI Agent Skills](https://github.com/makpromak/agent-skills) · [@MakaryProAI](https://www.youtube.com/@MakaryProAI)
