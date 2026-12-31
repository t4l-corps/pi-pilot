# Contributing

Thanks for contributing. pi-pilot stays small and its behaviour stays testable, and one maintainer reviews and merges everything, alone.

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
- The plan lives in the GitHub project https://github.com/orgs/t4l-corps/projects/1. Its fields are set on the issue, never on the pull request: **Status** (Backlog, Todo, In progress, Done), **Priority** (P0 urgent, P1 next, P2 some day), and **Executor** (Human, Agent, or Hybrid — agents do the work and a human steers and finishes it).
- When reporting a bug, never paste API keys or private code. Check `~/.pi-pilot/logs` excerpts first and redact anything sensitive before you share them.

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
- There is no size limit, but keep each pull request to one issue.
- The `pull request` workflow assigns the author and copies the labels of the issue, not the triage ones.
- The checks that must pass are `test` (on Linux and macOS) and `conventions`.
- Exempt from the branch and description rules are the release pull requests (release-please, or `dev` into `main`) and the pull request from `main` into `dev` that syncs `dev` after a release. Their title still has to follow the commit rules.
- To check locally before pushing:

```bash
scripts/conventions/check-branch.sh "$(git branch --show-current)"
scripts/conventions/check-title.sh "feat(models): your title"
```

## Releases

- release-please opens a release pull request on `main` after user-facing commits (`feat`, `fix`, or a breaking change) reach `main`; commits that are only `docs`, `test`, or `chore` produce no release.
- After a release, sync `dev` with a pull request from `main` into `dev`.

## Tests

Run all of these after a change:

```bash
tests/run.sh
node tests/watchdog-test.mjs
tests/models-test.sh
tests/ratings-test.sh
tests/install-test.sh
tests/conventions-test.sh
```

## Style

- Keep bash 3.2 compatibility.
- Add a test with each behaviour change.
