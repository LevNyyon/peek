# Peek

**A browser built for AI agents.** One small program for the Mac. An agent opens pages, reads them as text, clicks, fills forms and
stays signed in, with plain commands. A person looks in only when a step needs them.
Site: [peek.nyyon.com](https://peek.nyyon.com/)

```bash
curl -fsSL https://peek.nyyon.com/install.sh | sh
```

Apple silicon Macs, macOS 15 or newer. The installer puts one program in `~/.local/bin` and gives Claude Code a short note about it.
Any other agent learns it from `peek help`.

```
$ peek open github.com/login
ok
new page: Sign in to GitHub · GitHub | https://github.com/login | 14 to press, see lists them
$ peek see sign
3 button "Sign in"
4 button "Continue with Google"
7 button "Sign in with a passkey"
$ peek show
ok: the window is in front of the person. hide takes it away again
```

## What it does

- **Pages as a short list.** Every button, link and field with a number and its name. A number stays with its element.
- **Answers that say what changed.** A press answers with the new button, the ticked box, the new line of text, or the page it landed on.
- **Real clicks and keys.** The page sees a mouse and a keyboard. Forms, dropdowns, uploads, downloads, tabs, pictures of the page.
- **Logins that stay.** The person signs in once in the window (`peek show`), and the login is kept. Sign-in windows that open as a
  pop-up stay tied to their page. One site's login can be copied from Chrome, Arc, Brave or Edge; macOS asks the person each time.
- **Light.** It uses the WebKit already in macOS. About half the memory of Chrome on the same pages, and a download under 1 MB.

## A browser for each project

Peek is made for projects laid out as folders of steps (ICM: an `AGENTS.md`, a `CONTEXT.md`, one numbered folder per step).
`peek init` in the project's top folder writes `peek.rules`:

```
profile: my-flow                      # this project's own browser and logins
sites: example.com, accounts.google.com   # the only sites it may open
ask before: pay, delete, send         # a press named with one of these is left to a person
strict: yes                           # the pages themselves load nothing from elsewhere
```

A step's own folder may hold a `peek.step` with the same lines. It can only make that step stricter: fewer sites, more words.

Every command run below that folder uses that browser and those limits. Each step's folder keeps a `peek.log` of what was done
(what was pressed by name, where it landed, what was stopped; not what was typed into a page, the lines a page wrote, or the
words of a page's own messages), a `downloads/` folder and its pictures. Presses that
were refused are listed in `WAITING.md` for the person. `peek check <words>` is a step's check. `peek help icm` has the rest.

## What the limits are, and are not

The limits are kept by the browser, so text on a page cannot talk an agent past them, and a typo in the rules file stops everything
instead of removing a limit. They are there for mistakes and for pages that try to steer the agent.

They are not a wall against a person or a program with a shell on the same Mac: that one can edit the rules file, or read the
browser's stored cookies from disk. `ask before` goes by the name a button shows. It is checked against what the button shows, its hidden label, where a link goes and where its form sends, and peek
refuses what it cannot check there: a press by position, a press on another site's frame, a press on something covered, Enter
with no button to read, shortcut keys. That catches the plain press and many
disguised ones, not every page built to hide one. Treat it as a seatbelt: for what cannot be undone, use an account that cannot
do it. A command run outside the project uses another browser, with no limits. Peek has no command that prints a cookie's value, but a page that shows a secret shows it to
the agent too.

Also not there: Windows, Linux, Intel Macs, extensions, passkeys kept by the Mac, logins from Safari. Parts of a page that another
site draws in a frame show as one line and are pressed by position. The program is not signed with an Apple developer certificate.

## Building it

It needs [Blood](https://github.com/anomalyco/blood) 0.0.28 and the Xcode command line tools.

```bash
./check.sh     # compile, lint, the rule tests, the build, and the proof against made-up sites
./release.sh   # dist/: the page, the installer, the program
```

The commands and rules are Blood (`02-commands`); the engine is Objective-C over WebKit (`01-engine`, `03-logins`). `AGENTS.md`
says what always holds, and every folder has a `CONTEXT.md`.

MIT license. Made by [Nyyon](https://nyyon.com).
