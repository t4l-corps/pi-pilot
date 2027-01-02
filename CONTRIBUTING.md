# Contributing

Thanks for contributing. pi-pilot stays small and its behaviour stays testable, and one maintainer reviews and merges everything, alone.

[docs/internals.md](docs/internals.md) explains how pi-pilot works inside: where each thing is, how to try a change safely, and how to add a command with its test.

## Workflow at a glance

1. Open or pick an issue.
2. Branch from `dev`, named after the issue.
3. Make conventional commits.
4. Open a pull request into `dev` with `Closes #N`.
5. Keep the checks green.
6. The maintainer merges; releases go `dev` → `main` through release-please.

## Issues

- Every change starts from an issue: one issue is one branch and one pull request.
- Use one of the four forms: **Feature** for new behaviour, **Bug** for something that does not work as documented, **Task** for setup, documents, refactors and tests, and **Research or decision** for a question to answer before building. Blank issues are off.
- Security problems go in a private advisory as [SECURITY.md](SECURITY.md) says, never as an issue.
- Labels: `needs-triage` is added by every form until the maintainer reviews it, `needs-info` waits for more detail, `needs-decision` stays until the issue body says `**Decision:** ...`, and `research` marks a **Research or decision**.
- The direction and the order of the work are in [ROADMAP.md](ROADMAP.md). Every issue belongs to a milestone; see [How work moves](#how-work-moves).
- When reporting a bug, never paste API keys or private code. Check `~/.pi-pilot/logs` excerpts first and redact anything sensitive before you share them.

## How work moves

Work flows one issue at a time. There are no sprints or deadlines. The maintainer plans on a private board; everything a contributor needs is in the issue: its labels, its milestone and the issues that block it.

An issue can be started when its result can be checked, nothing is left to decide (no `needs-triage`, `needs-info` or `needs-decision` label) and no open issue blocks it.

**Level** says how much process an issue needs:

| Level | When | How |
|---|---|---|
| Trivial | Up to two files and no change in commands, files or formats that others use | Build it directly, with its test |
| Standard | One behavior with a clear result | Write the contract and the tests first, then build; someone who did not build it checks the result |
| Deep | Several areas, or something still unknown | Research or design first, then split it into issues |

An issue is done when its *Done when* list is met, the change has tests, the documentation matches and the checks pass.

### Taking an issue

1. Pick one that can be started. `good first issue` and `help wanted` are the best place to look.
2. Comment on it before you start, so two people do not do the same work. For an idea of your own, open an issue and wait until it is accepted.
3. Fork the repository and follow the steps above.

You can use AI agents. You are responsible for the result: read the whole diff, run the tests yourself and do not paste output that you did not see.

## Branches

```
main  <-  dev  <-  feat/<issue>-... | fix/<issue>-... | chore/<issue>-... | docs/<issue>-... | refactor/<issue>-... | test/<issue>-... | perf/<issue>-... | ci/<issue>-... | build/<issue>-...
main  <-  hotfix/<issue>-...  (then merged into dev too)
```

- `main` only receives releases (from `dev`, or release-please's branch) and hotfixes.
- `dev` is the integration branch; work branches start from `dev` and return through a pull request.
- Name: `<type>/<issue>-<short-description>`, lowercase kebab-case, at most 60 characters, e.g. `feat/17-issue-workflow`. The types are the ones `check-branch.sh` lists.
- Nobody pushes to `main` or `dev` directly.

## Commits

Use Conventional Commits:

```
<type>(<scope>)?!: <description>
```

- Types are: `feat fix refactor perf test docs build ci chore style revert`.
- The `<scope>` is optional and must be lowercase kebab-case.
- Add `!` for a breaking change.
- Start the description in lowercase, write it in the imperative, and do not end it with a period.
- Keep the subject at or under 72 characters.
- Leave a blank line between the subject and the body.
- Wrap body lines at 100 characters; lines that contain a URL are exempt.
- git's own `Merge`, `Revert`, `fixup!`, `squash!` and `amend!` messages are accepted.

release-please builds the changelog and the version from these messages.

## Pull requests

- Target `dev`. Only `dev`, release-please, and `hotfix/...` target `main`.
- The title follows the commit rules; it is what appears in the history.
- Fill in the template: the description must say what changed and why, and it must contain `Closes #<issue>` (or `Fixes` or `Resolves`) with the issue of the branch.
- Merging into `dev` closes the issue of the branch. The change reaches users with the next release.
- There is no size limit, but keep each pull request to one issue.
- The `pull request` workflow assigns the author and copies the labels of the issue, not the triage ones. For a fork, the maintainer does it.
- The checks that must pass are `test` (on Linux and macOS) and `conventions`.
- Exempt from the branch and description rules are the release pull requests (release-please, or `dev` into `main`) and the pull request from `main` into `dev` that syncs `dev` after a release. Their title still has to follow the commit rules.
- To check locally before pushing:

```bash
scripts/conventions/check-branch.sh "$(git branch --show-current)"
scripts/conventions/check-title.sh "feat(models): your title"
```

## Releases

- release-please opens a release pull request on `main` after user-facing commits (`feat`, `fix`, or a breaking change) reach `main`; commits that are only `docs`, `test`, or `chore` produce no release.
- Before the release pull request is merged, run `scripts/real-model-check.sh --model <provider/model>` once with a local model and once with a hosted one. Both runs must pass. The hosted run costs money; the script prints the cost.
- After a release, sync `dev` with a pull request from `main` into `dev`.

## Tests

Run both after a change:

```bash
tests/run.sh      # every suite, several at the same time: only the failures and a total
scripts/lint.sh   # shellcheck 0.11, without warnings
```

While you work on one area, run only its suites: `tests/run.sh clean` runs those whose path has `clean`, and `tests/launcher/clean-test.sh` runs one alone with its full output. The suites run at the same time, so each one must keep its files in its own temporary directory and pass alone. The launcher tests are in `tests/launcher/`, one file per area, with the setup of `helper.sh`.

## Style

- Keep bash 3.2 compatibility.
- Fix what shellcheck reports. If a warning is wrong, disable it for that line or file and say why.
- Add a test with each behaviour change.
