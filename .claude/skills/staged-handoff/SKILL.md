---
name: staged-handoff
description: Split a task into stages, give each stage the cheapest model that can do it, then run every stage in its own subagent on that model, moving up a model on failure. Run on Opus.
disable-model-invocation: true
---

# Staged handoff

Task: $ARGUMENTS

You plan and coordinate. You never do stage work yourself: subagents do it.

## 1. Plan

1. If you are not Opus, tell the user to run `/model opus` and start again. Stop.
2. Enter plan mode. Explore read-only only as far as you need to plan. Read `context.md` if the task needs project background.
3. Split the task into stages. Each stage must:
   - be small enough for one subagent to finish,
   - end in a state that can be checked (builds, tests pass, or a named check),
   - depend only on stages before it.
4. Give each stage a model:
   - `haiku`: mechanical work (renames, boilerplate, moving code, running existing tests).
   - `sonnet`: normal coding and debugging.
   - `opus`: design decisions, tricky bugs, anything risky or unclear.
   Pick the cheapest model that can likely do it.
5. Write the plan in exactly this format. Each subagent starts with no memory, so a stage's Context must hold everything it needs: files, decisions, commands, names.

```
# <task title>

Goal: <one or two lines>
Done means: <how we know the whole task is finished>

## Rules for every stage
- Do only the stage you were given. Do not start another one.
- Follow CLAUDE.md.
- Check your work as the stage's Check says.
- On success: set the stage's Status to `done` and write 1-3 lines in Notes (what changed, which files).
- On failure (the Check fails, or 3 attempts at the same problem fail): set Status to `failed (<your model>)`
  and write in Notes what you tried, the error, and your best guess at the cause.
- If this stage shows later stages are wrong: write `needs replan` in Notes, with one line on why.
- Your final reply is at most 5 lines: PASS or FAIL, what changed, and the evidence (a few log lines or a file path).

## Stage 1: <title>
Model: <haiku|sonnet|opus>
Status: pending
Do: <what to do>
Context: <everything a fresh session needs>
Check: <how to verify>
Notes:

## Stage 2: ...
```

6. Exit plan mode so the user can approve the plan. Claude Code saves it in `~/.claude/plans/` under a random name. Note its full path.

## 2. Run

After the user approves, run the stages in order without asking the user anything:

1. For the next stage that is not `done`, launch a general-purpose subagent with `model` set to the stage's Model and this prompt:
   `Read <plan file full path>. Do stage <N> only, following "Rules for every stage".`
2. When it returns, read only that stage's Status and Notes from the plan file (grep, not the whole file). Do not read code or logs yourself.
3. Then:
   - `done`: go to the next stage.
   - `failed`: set the stage's Model one step up (haiku -> sonnet -> opus) and run the same stage again.
     If it already failed on opus, set Status to `blocked` and stop.
   - `needs replan` in Notes: fix the later stages in the plan file yourself, then continue.
4. Never run two stages at once. Never retry a stage on the same model.

## 3. Report

When all stages are done, or a stage is blocked, reply with at most 10 lines:
which stages passed, which model each needed, anything blocked and why, and the plan file path.
