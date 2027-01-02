# How pi-pilot works inside

For whoever changes pi-pilot. [README.md](../README.md) says how to use it.

## From `spawn` to the summary

1. `bin/pi-pilot` loads the libraries of `lib/` and calls `cmd_spawn()`.
2. `cmd_spawn()` checks the arguments, loads the role (`load_role()`), chooses a model, and creates the worktree and the branch `agent/<worker>`. It copies the task, writes the run file (`write_meta()`) and starts the turn (`launch_run()`). Just before the worktree is created, `_warn_repeated_task()` (in `lib/pi-pilot-repeat.sh`) warns on stderr if the same text already failed here: it compares the copy with the first turns in `tasks/` and reads the summaries of the matches; it never stops the spawn. `compare` sets `PI_PILOT_COMPARE=1` on its contestant spawns; `cmd_spawn()` reads it and unsets it, so the worker never sees it.
3. The turn is another process, `pi-pilot _run <run file>`, which runs `cmd_run()`. It starts Pi in its own process group, with the role, the worker contract and the task, and waits.
4. Pi writes one JSON event per line to a file. `detect_failure()` reads them: Pi can exit 0 after a provider error or an answer cut in half.
5. `cmd_run()` checks the files that changed: none for read roles, and only those of the task for the others (`check_turn_scope()`).
6. `handoff_read()` takes the result block that ends the answer, and compares the commands it names with the ones that ran.
7. `write_summary()` writes the summary, `finish_run()` the exit code, and `spawn` ends with that code.

`cmd_send()` is the same from step 2 on, with the worktree, model and Pi session of the teammate. `cmd_wait()` only waits for the exit code.

## Where things are

| I want to change | Look in |
|---|---|
| The help, a setting or the list of commands | `bin/pi-pilot` |
| Messages, roles, repository names, private repositories, whether a process is alive | `lib/pi-pilot-common.sh` |
| `spawn`, `send`, `status`, `wait`, `show` | `lib/pi-pilot-teammates.sh` |
| How Pi is called, when a turn fails, what the summary says | `lib/pi-pilot-run.sh` |
| Which files a task allows | `lib/pi-pilot-scope.sh` |
| The result block of a worker and `report` | `lib/pi-pilot-handoff.sh` |
| `qa`: the snapshot, what QA is told, when a `PASS` is doubted | `lib/pi-pilot-qa.sh`, `roles/qa.md` |
| `clean` and `prune` | `lib/pi-pilot-clean.sh` |
| `usage` | `lib/pi-pilot-usage.sh` |
| `version`, `update`, `pin`, `unpin` and the session hook | `lib/pi-pilot-update.sh` |
| The model catalog, tiers, budgets and failover | `lib/pi-pilot-models.sh`, `models.default.conf` |
| The warning about a repeated task | `lib/pi-pilot-repeat.sh` |
| Verdicts and ratings | `lib/pi-pilot-ratings.sh` |
| `compare` | `lib/pi-pilot-compare.sh` |
| The limits of a turn inside Pi | `extensions/pi-pilot-watchdog.ts` |
| What the orchestrator and the workers are told | `skill/pi-pilot/SKILL.md`, `skill/pi-pilot/worker-contract.md`, `roles/` |
| The installer | `install.sh`, `get.sh`, `scripts/post-update` |

The first six libraries that `bin/pi-pilot` names are always loaded. Models, ratings, compare, scope, handoff, QA and repeat are loaded by `load_models_lib()` and the functions next to it, only by what needs them. `load_repeat_lib()` returns a status instead of calling `die()`, so a missing repeat library only turns the warning off. The header of each library says what it uses from the others.

**Where is a model chosen?** In `_pick_model()`: first the best rated model for the role (`ratings_spawn_pick()`), then the first usable one of the tier (`default_model()`, which takes it from `failover_order()`). `--model` skips both. `enforce_retention_policy()` then refuses a model that a private repository does not accept.

**Where does a role's prompt come from?** In `role_prompt()`: the base body when the role has `extends`, an empty line, then the role's own body. `load_role()` fills the settings of the base in where the role sets none (`role_value()`), and refuses a base that has `extends` too.

**Where is a turn stopped?** In three places. The watchdog extension warns the worker and then takes its tools away. `start_kill_timer()` kills the process group at the last limit, also when Pi does not answer. `on_run_signal()` ends it when the launcher is interrupted.

## Files that pi-pilot writes

Everything is under `PI_PILOT_HOME` (`~/.pi-pilot` by default), never in the repository of the user.

| File | Written by | Read by |
|---|---|---|
| `teams/<repo>/<worker>/teammate.json`: role, model, session, turns | `spawn`, `send` | almost every command |
| `teams/<repo>/<worker>/system.md`: the text of the role | `spawn` | each turn |
| `teams/<repo>/<worker>/qa.json`: the last QA and the commit it checked | `qa` | the orchestrator |
| `tasks/<repo>/<worker>-<ts>.md`: the task or message of a turn | `spawn`, `send` | Pi, the check of files, the repeat warning |
| `logs/<repo>/<worker>-<ts>.meta`: the run file | `write_meta()` | `cmd_run()`, `status` |
| `logs/<repo>/<worker>-<ts>.jsonl`: the events of Pi | Pi | the summary, `usage`, budgets |
| `logs/<repo>/<worker>-<ts>.summary.md` | `write_summary()` | `wait`, `show`, `compare` |
| `logs/<repo>/<worker>-<ts>.handoff.json`: the result of the worker, checked | `cmd_run()` | `report` |
| `logs/<repo>/<worker>.latest`, `.pid`, `.exit`: the state of the last turn | `launch_run()`, `cmd_run()` | `worker_state()` |
| `worktrees/<repo>/<worker>`: the work | the worker | you, `clean` |
| `models.conf`: what `models set` changes | `models set` | the models library |
| `ratings/verdicts.jsonl` | `verdict` | the ratings library |
| `state/`: caches, notices and the state of updates | models and update libraries | the same |

## Try a change safely

Run the launcher of your checkout with another state directory. It uses its own `lib/` and `roles/`, and does not touch the installed copy:

```bash
export PI_PILOT_HOME="$(mktemp -d)"
~/src/pi-pilot/bin/pi-pilot status
```

`spawn` still calls the real Pi, and your models cost what they cost. To try a turn for free, put the fake Pi of the tests first in `PATH`:

```bash
bin=$(mktemp -d); cp tests/fake-pi "$bin/pi"; echo success > "$bin/mode"
cd some-repository && PATH="$bin:$PATH" ~/src/pi-pilot/bin/pi-pilot spawn try --message "anything" --model opencode-go/glm-5.3-flash
```

Do not run `update`, `pin` or `install.sh` from a checkout to try something: they change the installed copy.

## Tests

The launcher tests, in `tests/launcher/`, run the real launcher with the fake Pi, `tests/fake-pi`. The fake reads what to do from a file, which `mode()` of `tests/launcher/helper.sh` writes: `success` changes a file, `success_nochanges` changes nothing, `script` runs the commands of a file, and others fail in the ways that Pi can fail. It also saves its arguments in `last-pi-args`, so a test can check how Pi was called.

To add a command, for example `pi-pilot hello`:

1. Write the test first, in the file of its area or in a new `tests/launcher/hello-test.sh`; `tests/run.sh` finds it by its name.

   ```bash
   #!/bin/bash
   . "$(dirname "$0")/helper.sh"

   mode success
   "$PW" spawn w1 $T >/dev/null 2>&1
   out=$("$PW" hello w1 2>&1); check "hello exits 0" 0 "$?"
   check "hello names the worker" "hello w1" "$out"
   "$PW" hello >/dev/null 2>&1; check "hello without a name exits 64" 64 "$?"

   finish
   ```

   `$PW` is the launcher, `$T` a task with a model, and `check` compares the expected value with the real one.

2. Run it and see it fail: `tests/run.sh hello`.
3. Write `cmd_hello` in the library of its area. `usage_die()` is for a wrong argument (exit 64) and `die()` for something that is not in place (exit 65).
4. A loop over the options must `shift` each one, or the command never ends; `cmd_show()` is a good model.
5. Add it to the `case` at the end of `bin/pi-pilot` and to `usage()` in the same file.
6. Run `tests/run.sh` and `scripts/lint.sh`, and add the command to README.md.
