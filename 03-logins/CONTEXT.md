# 03 Logins

**In:** a browser's name and one site, from `import` in `02-commands/commands.blood`.
**Does:** `chrome.m` copies that browser's cookie file to a private folder, asks macOS for the browser's key (macOS asks the
person, once per run), opens the cookies of the hosts it is told to, puts them in Peek's own store, deletes the copy.
**Out:** a count. Never a value.
**Checked by:** `05-proof` with a made-up cookie file in Chrome's format. The keychain question of a real import is not covered there.

Which hosts count as the site is decided by `belongs` in `02-commands/rules.blood`, not here. Safari is not supported
(its cookie file needs Full Disk Access). Signing in by hand in the window (`peek show`) needs none of this.
