# 02 The commands

**In:** one line of text from an agent.
**Does:** `rules.blood` turns words into decisions and has no `needs`, so the compiler guarantees it touches nothing.
`commands.blood` is the list of commands: each one is a few calls to the engine.
**Out:** one plain text answer. It starts with `error` when the command failed (the program then exits 1).
**Checked by:** `rules_tests.blood`, whose test names are the rules in plain English, and `05-proof`.

A new command: add its arm in `act`, its line in `HELP`, one check in `05-proof/proof.mjs`, and its line in `04-install/SKILL.md`.

A project's own browser: `peek.rules` is found by the client walking up from the folder it is run in (`find_rules`), parsed by
`parse_rules`, and applied in `serve` and `act` on every command. `owned_by` ties a browser to the first rules file that used it. A step's `peek.step` is merged by `narrowed`.
