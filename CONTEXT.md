# Which folder for which task

| The task | Folder |
|---|---|
| How a page is opened, pressed, typed into, pictured; tabs; the window a person sees; the socket | `01-engine` |
| What a command means, a new command, a rule about what is allowed, a project's `peek.rules` | `02-commands` |
| Copying a login from another browser | `03-logins` |
| How people get it: the installer and the note that teaches an agent to use it | `04-install` |
| Proving it works | `05-proof` |
| The page at peek.nyyon.com | `06-page` |

`./check.sh` runs everything: compile, lint, the rule tests, the build, the proof. `./release.sh` makes `dist/`: the page, the
installer with the checksums written into it, and the program.
