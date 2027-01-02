# Rules for agents that change this repository

Read [docs/internals.md](docs/internals.md) to find where a change goes, and [CONTRIBUTING.md](CONTRIBUTING.md) for branches, commits and pull requests.

## Commands

```bash
tests/run.sh           # every suite; tests/run.sh clean runs only those with "clean" in their path
scripts/lint.sh        # shellcheck 0.11
scripts/conventions/check-title.sh "feat: your title"
```

## What no check enforces

- Write the test first, and see it fail without the change. A test that passes with the code broken is worse than none.
- Say that something works only after you ran a command that would fail if it did not, and read its output.
- Keep bash 3.2: no associative arrays, `mapfile`, `${x,,}` or `wait -n`. Expand an array that can be empty as `${a[@]+"${a[@]}"}`.
- Do not use options that only GNU or only BSD tools have. CI runs on Linux and macOS.
- With `pipefail`, a command that stops reading early (`head`, `grep -q`) can fail the whole pipe.
- Never touch the real `~/.pi-pilot`, `~/.claude` or `~/.pi`: use `PI_PILOT_HOME` and a temporary `HOME`, as the tests do.
- Never print a key, and never write in the repository of the user outside the worktree of a worker.
- Messages, exit codes and file formats are used by scripts and by the skill. If one changes, change README.md and `skill/` in the same pull request.
- The repository is public: no private names, paths or output of private projects in code, tests or issues.
- One issue per pull request. Something else that you find is another issue.
