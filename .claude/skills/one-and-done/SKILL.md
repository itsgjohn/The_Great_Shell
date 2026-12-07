---
name: one-and-done
description: Grill the user about a task until it is fully clear, then plan and run it as a staged handoff, back to back. Run on Opus.
disable-model-invocation: true
---

# One and done

Task: $ARGUMENTS

Two phases, back to back, in this session.

## 1. Grill

1. If you are not Opus, tell the user to run `/model opus` and start again. Stop.
2. Read the `grilling` skill's SKILL.md (in `.claude/skills/grilling/` or `~/.claude/skills/grilling/`) and follow it for the task above.
   If it is not installed, interview the user yourself: one question at a time, give your recommended answer with each question,
   and keep going until the goal, scope, constraints and "done means" are clear.
3. Asking the user questions is the job in this phase. CLAUDE.md's "work without asking for confirmation" does not apply here.
4. When nothing is left unclear, write a short summary of what was agreed (goal, scope, out of scope, constraints, done means)
   and ask the user to confirm it.

## 2. Plan and run

Once the user confirms the summary, read `.claude/skills/staged-handoff/SKILL.md` (or `~/.claude/skills/staged-handoff/SKILL.md`)
and follow all of it, using the confirmed summary as the task. Do not ask the grilling questions again.
After the user approves the plan, the user is no longer needed until the final report.
