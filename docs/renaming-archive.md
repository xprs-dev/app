# Renaming: the machine is an "archive" (2026-12-19)

A machine that keeps messages and files for other people is an **archive**,
as a machine that serves pages is a server. Each phone has an archive.
"Archiver" is the person who archives, and is rarely the right word.

The wire never used the old word: stations say `serve:archive`. Everything a
person reads says "archive" since this date: the app's labels in every
language, the web page, xprs.dev, the Devices, Mesh and Chat wapps, the
boards and the server's own texts. The documentation followed the same day:
the specification (`spec/XPRS.md`, section 12 is now "Archive") and the docs of
the app, core, server, firmware, portal, apps and reticulum-dart. Code
blocks, `quoted` names and changelogs were left as they are.

## Kept for older installations, to be removed

1.16 is the last stable release, and stations and phones running it still
call the old names. The new names were added beside the old ones; the old
ones answer exactly as before.

| old name | new name | where | remove |
|---|---|---|---|
| `GET/POST /api/xprs/archiver` | `/api/xprs/archive` | phone remote API (`remote_api_service_io.dart`), server and every core host (`xprs_bench_status.dart`, `kXprsArchiverStatusPath`) | about 2027-01-19, once callers moved |
| wapp import `hal_xprs_archivers` | `hal_xprs_archives` | host (`wapp_engine.dart`), header `apps/hal/xprs_wasm_hal.h` | wapps move to the new name once every installed app knows it (an updated wapp calling the new name on an older app fails to load); then remove the old import, about 2027-01-19 |
| server option `public_archiver`, flag `--public-archiver` | `public_archive`, `--public-archive` | server `server_config.dart` `formerOptionNames`, `cli.dart` | never automatically: a config file is not rewritten by an update, so the old name stays readable while servers configured before this date run. New installations write the new name |

Removing an old name means: delete it from the table above, from the code
named there, and from the tests that check it still answers.

## Not renamed yet

Field names inside API answers (`archivers`, `archiver`, `archiverAuto`, ...),
translation keys (`archiver.*`), file, class and log names, and document
file names such as `docs/archiver.md` (many links and notes point at them). People never see
them; renaming them would break old stations talking to new pages. A later
step can rename them with the same duplicate-then-remove pattern.
