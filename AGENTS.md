# Peek

A browser for agents. One small program: an agent gives it one command a call (`peek open`, `peek see`, `peek click 3`) and gets
plain text back. A person can look in (`peek show`), sign in or do one step by hand, and hand it back. Logins stay between runs.
A project that is laid out as folders of steps (ICM) gives itself its own browser, limits and log with one file, `peek.rules`.
The pages are drawn by the WebKit that is already in macOS; the commands and their rules are written in Blood.

Apple silicon Macs, macOS 15 or newer. Version 0.5.4.

## What always holds

- **The engine obeys, the rules decide.** `01-engine` and `03-logins` are the only code that touches WebKit, the socket, the
  keychain or another browser's files, and they make no decisions. What a command means is in `02-commands`.
- **Peek has no command that prints a cookie's value.** What was typed into a page, the lines a page wrote and the words of its
  messages are kept out of the logs; a page's title and address, and a command's own words, are in them. `cookies` lists sites and
  names only, and `see` never prints what is in a password field.
- **A login is copied for one named site at a time**, and macOS asks the person every time. `belongs` in `02-commands/rules.blood`
  is that rule; never widen it.
- **A project's `peek.rules` is kept by the browser, not by the agent.** Its browser opens only its sites and leaves the presses it
  names to a person. A line it does not understand stops everything. Never add a way around it.
- **A step can only be stricter than its project.** `peek.step` in a step's folder narrows; `narrowed` in `rules.blood` is that
  rule and its tests say so.
- **Say what the limits are for, and no more.** They stop mistakes and text on a page that tries to steer the agent. They do not
  stop a person or program with a shell that sets out to remove them, and no document here may claim they do.
- **Peek's own scripts run where the page cannot reach them.** Only the agent's `js` runs in the page.
- **An acting command answers with what it did and what changed.** Numbers stay with their element.
- **Nothing is sent anywhere.** No telemetry, no account, no server of ours.
- **Small on purpose.** Before adding a command, check that `js` cannot already do it. No dependency beyond macOS itself.
- Done means `./check.sh` passes. Never change a test in `02-commands/rules_tests.blood` or a line in `05-proof` to make it pass.
- Blood is pre-alpha: a new Blood version may need small fixes here.

@CONTEXT.md
