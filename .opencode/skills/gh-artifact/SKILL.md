---
name: gh-artifact
description: Download GitHub Actions workflow artifacts with local gh/git/aria2c via build/dl-ipa/gh-artifact.py. Use when fetching CI build artifacts, IPA/tIPA packages, logs, or any artifact from a GitHub Actions run.
---

# gh-artifact

Use this skill when the task involves downloading GitHub Actions artifacts for this repository.

## Script

- Repository-relative path: `build/dl-ipa/gh-artifact.py`
- Run from repository root:

  ```sh
  python build/dl-ipa/gh-artifact.py [options]
  ```

- Run from `build/dl-ipa`:

  ```sh
  python gh-artifact.py [options]
  ```

## Requirements

- `gh` is required and must be authenticated (`gh auth login`).
- `git` is optional; used to infer `-R owner/repo` and mark the local HEAD run.
- `aria2c` is optional; if missing, the script falls back to single-threaded HTTP download.
- Python 3.

## Common usage

Interactive selection of run and artifacts:

```sh
python build/dl-ipa/gh-artifact.py
```

Latest run, all artifacts:

```sh
python build/dl-ipa/gh-artifact.py --latest --all
```

Latest run, artifacts whose name contains `tipa`:

```sh
python build/dl-ipa/gh-artifact.py --latest -a tipa
```

Specific repository and run, download and extract:

```sh
python build/dl-ipa/gh-artifact.py -R owner/repo --run 123456789 -x -o dist
```

Force plain menu / disable color in odd terminals:

```sh
python build/dl-ipa/gh-artifact.py --no-tui --no-color
```

## Important options

| Option | Meaning |
| --- | --- |
| `-R, --repo owner/repo` | Target repository; inferred from git remote when omitted |
| `-n, --limit N` | Number of recent runs to show (default 20) |
| `-w, --workflow NAME` | Filter runs by workflow name |
| `--run ID` | Use a specific run ID |
| `--latest` | Use the most recent run |
| `-a, --artifact NAME` | Select artifacts whose name contains NAME; repeatable |
| `--all` | Download every non-expired artifact in the run |
| `-o, --outdir DIR` | Output directory (default `artifacts`) |
| `-x, --extract` | Extract each ZIP into a same-named subdirectory |
| `-j, --jobs N` | aria2c connection count (default 8) |
| `--no-tui` | Use numbered menu instead of full-screen TUI |
| `--tui` | Force full-screen TUI |
| `--no-color` | Disable colored output |

## Behavior notes

- Artifact downloads use `gh api` to resolve a short-lived pre-signed Azure Blob URL, then download directly with `aria2c` when available.
- Authorization is not passed to `aria2c`; the pre-signed URL already contains authentication.
- Expired artifacts are skipped automatically.
- Existing destination ZIP files are removed before downloading to avoid stale partial files.
- ZIP extraction rejects paths that escape the destination directory.
- Non-interactive environments should use `--latest`, `--run`, `-a`, or `--all`; otherwise the script exits when stdin is unavailable.

## Troubleshooting

- `找不到 gh` / auth errors: install GitHub CLI and run `gh auth login`.
- `当前目录不是 git 仓库`: pass `-R owner/repo`, or run from a git checkout with an origin remote.
- `没有匹配 ... 的产物`: check artifact names with an interactive run first, then use the exact substring.
- `aria2c` missing: expected fallback message; download will be slower but still works.
- Expired/410 artifacts: rerun the workflow or choose a newer run.
```

path: E:\Projects\dlipa\dlipa-rebuild-glm\.opencode\skills\gh-artifact\SKILL.md