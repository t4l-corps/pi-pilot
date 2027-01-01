# Roadmap

pi-pilot separates deciding from doing. The orchestrator, a strong model, understands the request, splits it and decides. Teammates on cheaper or local models do the work in isolated worktrees. What is accepted depends on evidence, not on what a model claims.

## Principles

- **Process follows risk.** A small change is built directly; a large one is researched, split and reviewed. Neither gets the process of the other.
- **Evidence over claims.** A command that ran and its exit code count. "It works" does not.
- **The builder does not approve its own work.** The check comes from someone who did not see how it was built.
- **Plain code controls the flow.** Limits, retries, order and merging do not depend on a model.
- **Small context.** A teammate gets its goal, contracts, files, limits and checks, and nothing else.
- **The user decides what costs money or sends code elsewhere.** Local models come first.

## The main path

In this order. There are no dates.

| Milestone | Result |
|---|---|
| [1. Solid base](https://github.com/t4l-corps/pi-pilot/milestone/1) | Known bugs fixed, and code and tests split so several changes can move at once |
| [2. Missions](https://github.com/t4l-corps/pi-pilot/milestone/2) | One command builds, checks with an independent QA, retries within limits and integrates |
| [3. Models that learn](https://github.com/t4l-corps/pi-pilot/milestone/6) | The choice of model improves with the results of real work |
| [4. Plans](https://github.com/t4l-corps/pi-pilot/milestone/7) | Several missions run in phases, in order or in parallel |
| [5. Live teammates](https://github.com/t4l-corps/pi-pilot/milestone/8) | A teammate can be corrected while it works |

## Independent tracks

These can move at any time and are a good place to contribute.

| Milestone | Result |
|---|---|
| [Open source](https://github.com/t4l-corps/pi-pilot/milestone/9) | Anyone can understand, run and change pi-pilot |
| [More orchestrators](https://github.com/t4l-corps/pi-pilot/milestone/3) | It works from agents other than Claude Code |
| [Usage data and TUI](https://github.com/t4l-corps/pi-pilot/milestone/4) | Data for other tools, and a terminal menu |
| [Native Windows](https://github.com/t4l-corps/pi-pilot/milestone/5) | It runs on Windows without WSL |

An issue in a milestone is not a promise: the ones with the label `needs-decision` can still be rejected.

## Not planned

- Teammates that start other teammates: there is one level of delegation.
- Pushing or publishing: pi-pilot never pushes.
- Agents that talk to each other without the orchestrator.

To take part, read [CONTRIBUTING.md](CONTRIBUTING.md).
