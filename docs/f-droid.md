# F-Droid

XPRS is submitted to F-Droid. This document holds everything needed to follow
that submission, answer the maintainers, ship updates through F-Droid, and keep
the app acceptable to it: the links, the review workflow, the recipe, how to
test it locally, and the audit that made the app pass.

## Links

| Link | What it is for |
|---|---|
| https://gitlab.com/fdroid/fdroiddata/-/merge_requests/48456 | **The submission thread** ("New app: XPRS"). The F-Droid maintainers review the app here and post their feedback as comments. Everything in section 3 is about reading and answering it. |
| https://gitlab.com/brito500/fdroiddata/-/tree/com.xprs.app | The source branch of that merge request, on the `brito500` fork of fdroiddata. Pushing a commit to this branch updates the merge request. |
| https://gitlab.com/brito500/fdroiddata/-/pipelines?ref=com.xprs.app | The CI pipelines of that branch: lint, schema, `fdroid build`, and the others. They run on every push. |
| https://gitlab.com/fdroid/fdroiddata | The upstream repository of every F-Droid build recipe. Once merged, the XPRS recipe lives at `metadata/com.xprs.app.yml`. |
| https://f-droid.org/packages/com.xprs.app/ | The XPRS page on F-Droid. It exists only after the merge request is merged and the next F-Droid index is published. |
| https://gitlab.com/fdroid/fdroiddata/-/merge_requests/31380 | The earlier geogram submission (closed without merge). Its review comments are why the XPRS recipe pins Flutter in the repository, uses a commit hash, and turns off the DependencyInfoBlock (section 7). |
| https://f-droid.org/docs/Inclusion_Policy/ | The rules an app must meet: free software throughout, built from source, no proprietary dependencies. |
| https://f-droid.org/docs/Anti-Features/ | The warning tags F-Droid attaches to apps (NonFreeNet, NonFreeDep, Tracking and others). Section 9 is how XPRS avoids them. |
| https://f-droid.org/docs/Build_Metadata_Reference/ | The reference for every field of the recipe (`Builds`, `srclibs`, `rm`, `prebuild`, `UpdateCheckMode` and so on). |
| https://gitlab.com/fdroid/fdroiddata/-/blob/master/CONTRIBUTING.md | How to contribute to fdroiddata, including the merge request templates. |
| https://gitlab.com/fdroid/fdroiddata/-/blob/master/templates/build-flutter.yml | fdroiddata's template for Flutter apps. The reviewers point to it. |
| https://f-droid.org/docs/Reproducible_Builds/ | Reproducible builds: F-Droid rebuilds the app and ships the developer's own signed APK when the two match. XPRS uses them (section 5). |
| https://f-droid.org/api/v1/packages/com.xprs.app | F-Droid's index entry for XPRS: the versions it publishes. The app reads it when "Updates only from F-Droid" is on. |
| https://xprs.dev/downloads/ | The current release files, served by the `xprs-dev/downloads` repository (GitHub Pages, deployed as an artifact, no binaries in git). The update feed's URLs point here, never at github.com. |
| https://github.com/xprs-dev/downloads | That repository. Its hourly `publish.yml` copies the newest stable and newest release's files from the GitHub releases. |
| https://gitlab.com/-/user_settings/personal_access_tokens | Where the GitLab token used by section 3 is created and revoked. |
| `fdroid/` (this repository) | The recipe as a template (`com.xprs.app.yml`), the XPRS srclibs, and `buildserver-build.sh`, which builds an APK the way F-Droid does. `tool/fdroid_recipe.py` renders the recipe for a release (section 7). |
| `fastlane/metadata/android/en-US/` (this repository) | The store listing F-Droid shows: title, short and full description, icon, screenshots, and one changelog per versionCode. F-Droid reads it from the tagged release. |
| `tool/fdroid_scan.py`, `tool/build_bundled_wapps.py` (this repository) | The APK audit scanner, and the script that rebuilds every bundled wasm module from source (sections 8 and 9). |

## 1. What F-Droid is, and why XPRS is there

F-Droid is an app store for Android that carries only free and open source
software. It does not take the developer's APK: it builds every app itself,
from the published source, on its own build servers, from a recipe in the
public fdroiddata repository. It then signs the result and distributes it. An
app that needs proprietary libraries (Google Play Services, Firebase), contains
prebuilt binaries, tracks its users, or depends on non-free network services
is either refused or carries a visible anti-feature warning.

For XPRS this matters twice over. Its users are exactly the people who look for
software that works without Google, without accounts and without a server in
the middle, and many of them install only from F-Droid. And F-Droid's rules are
a useful external check: getting through them forced the app to lose Play
Services, a hidden third-party IP lookup, GitHub downloads at build time and at
run time, proprietary AI presets, a non-free audio codec, and every binary
that could not be rebuilt from source.

XPRS is a **reproducible build** on F-Droid. F-Droid still builds every APK
itself, but it then compares its build with the APK of the same version in our
GitHub release, and when the two are identical apart from the signature it
publishes ours, signed with the XPRS release key. So F-Droid, xprs.dev and the
in-app updater all hand out the very same APKs, and a phone can move between
them in either direction without reinstalling (which would lose its identity).

The in-app updater stays in every build, F-Droid's included, with its
`REQUEST_INSTALL_PACKAGES` permission. XPRS is multiplatform: the updater is
how Windows, Linux and non-F-Droid Android installs get new versions, and how a
phone updates from a nearby station or an always-on archiver over Reticulum
with no internet at all. What F-Droid installs is told apart at run time:
**"Updates only from F-Droid"** (Settings, Updates) is on by default when an
F-Droid client installed the app. With it on, XPRS never downloads itself; it
asks F-Droid's index which version it publishes and, when that is newer, opens
the F-Droid client on XPRS to install it. For geogram, F-Droid's only objection
to the updater was downloading binaries from github.com; the update feed's
files are on xprs.dev/downloads.

**Automatic updates are off for an F-Droid install.** The recipe template
passes `--dart-define=AUTO_UPDATE_CHECK=false` (`UpdateService.autoCheckEnabled`).
`linsui` asked for it on 2026-10-15 after a community reviewer, who had
installed the F-Droid-built APK with adb rather than an F-Droid client, saw
the notice for a newer release: an APK a store ships must not announce
versions from anywhere else, whoever installed it. Since F-Droid ships the APK
the release pipeline builds from the same template, every Android release
carries the define, the one on xprs.dev too. It used to switch the check off
for every install, so no Android release ever looked for updates by itself.
Since 2026-11 the define decides only an install with no installer on record
(adb, the reviewer's case); an F-Droid client install is off because of who
installed it, and an install from xprs.dev checks every six hours and
downloads in the background ([updates.md](updates.md) §6.2, which also lists
the alternatives if F-Droid objects). Keep the define on every store build.

## 2. Current state

* **Submitted** 2026-09-10 as fdroiddata !48456, for v1.2.15 (versionCode
  353, commit `bc86ce6caa3991f028616898ac56ee93b46adb9a`), as one universal
  APK with the self-updater compiled out. Every pipeline job passed on the
  first run.
* **2026-09-11:** the merge request carries the "New App" and
  "waiting-for-upstream" labels, and `licaon-kter` asked why reproducible
  builds were declined. They are now in place (section 5): the release pipeline builds in F-Droid's buildserver
  image, the release key exists, and the recipe has one build per ABI with
  `binary:` and `AllowedAPKSigningKeys`.
* **v1.2.17** (2026-09-11, versionCodes 1000370, 2000370 and 4000370) is the
  first release built this way. Each of its three APKs passed `verify_apks` in
  `release.yml`. Before it, a local arm64 build of commit `f132eb1` in the
  buildserver image matched CI's signed APK of that commit, the check across
  two machines. The recipe for v1.2.17 was pushed to the merge request branch
  the same day, and the branch's `fdroid build` job rebuilt all three APKs and
  reported "compared built binary to supplied reference binary successfully"
  and the allowed signer for each (pipeline 2841052939).
* **Answered** on the thread the same day (reproducible builds adopted; the
  updater stays, and an F-Droid install updates through F-Droid by default).
  The description's checklist now ticks reproducible builds and per-ABI APKs.
* **2026-09-15:** `linsui` asked for an ABI split with F-Droid's version code
  scheme (`versionCode * 10 + abi`), the label moved to "waiting-on-response",
  and the answer on the thread is that the split is already there: what differs
  is the multiplier. `abi * 1,000,000 + N` was chosen because the codes already
  released (up to 4358 under Flutter's scheme, now 4000370) are above what
  `N * 10 + abi` would produce, so that scheme would make Android refuse the
  update on every installed device. The offer on the thread is to switch and
  raise the build number base once, above 400038, if they prefer it.
  Also pushed: the wapps source repository was renamed to `xprs-dev/apps`, so
  the srclib URL had to follow (fdroiddata's "git redirect" job refuses a URL
  that redirects).
* **2026-09-16:** `linsui` answered that the scheme has to change and the ABI
  code has to sit in the lower digits, whatever the rest looks like. So the
  codes are now N x 10 plus the ABI digit, and N carries a base of 400,000 to
  stay above what v1.2.17 shipped. **v1.2.18** (build 400395, codes 4003951,
  4003952 and 4003953) is the first release under it, and its recipe went to
  the merge request branch. The same day `linsui` called the merge request
  "mostly ready", waiting for an on-device test behind some 200 others.
* **2026-10-03 to 2026-10-13:** `mezinster` found a security issue while
  reviewing and reported it through GitHub private vulnerability reporting
  (enabled for that purpose). Both findings are fixed in **v1.2.26** (the
  remote-control API off by default and loopback-only; the identity backup in
  shared storage always encrypted), and the merge request points at it.
* **2026-10-15:** a community reviewer tested v1.2.26 on a phone (reproducible
  build verified for all three ABIs, permissions coherent, "Ready") and saw
  the in-app notice for v1.2.27. `linsui`: "Please disable this." The
  start-up check is now compiled out of the store build (section 1, section
  7), from the next release on; the merge request has to move to that
  release. Non-blocking nit from the same review: `MANAGE_EXTERNAL_STORAGE`
  is broad, and SAF could cover the identity backup. Answered on the thread on
  2026-10-17.
* **2026-10-17:** v1.2.28 cut with the start-up check compiled out. Its first
  release build failed F-Droid's scanner on the gzipped web chat page (section
  7); the page is bundled plain since, and the tag was moved to the fixed
  commit before anything had been published for it.
* **2026-11-04 17:30 UTC: MERGED.** fdroiddata !48456 is in `master` as
  `metadata/com.xprs.app.yml`, pointing at v1.3.8 (codes 4005311-3, commit
  `2b11e33`), reproducible against the GitHub release APKs, with
  `UpdateCheckMode: Tags` so later `vX.Y.Z` tags (v1.4.0 was cut 2026-11-06)
  are picked up by `checkupdates` without a new merge request.
* **Why it is not listed yet (checked 2026-11-06):** the merge landed after
  the build cycle that started 2026-11-04 12:10 UTC had begun, and that cycle
  ran until 2026-11-06 01:13 UTC without the app. F-Droid's cycles are
  sequential — `build` (one to two days), then `publish` and `update`, then the
  index and the mirrors — so a newly merged app appears at the earliest at
  the end of the NEXT full cycle, typically four to ten days after the merge.
  The public status files say where things are:
  https://f-droid.org/repo/status/running.json (what is running now),
  build.json / publish.json / update.json (the last of each), and once a
  build has run the log is at
  https://monitor.f-droid.org/builds/log/com.xprs.app/4005313. The package
  page and https://f-droid.org/api/v1/packages/com.xprs.app answer 404
  until the index carries it. Nothing on our side is pending.
* **2026-11-08: built.** The cycle of 2026-11-06 20:30 to 2026-11-08 16:26
  UTC built 4005311, 4005312 and 4005313 (v1.3.8): "compared built binary to
  supplied reference binary successfully". `checkupdates` had added v1.4.0
  (4005421-3), not built yet. The package page waits for the next
  `publish`/`update`.
* **2026-11-08: the recipe in fdroiddata cannot build v1.5.0 or later.**
  Since v1.5.0 the app has a path dependency on `../core` (xprs-dev/core),
  and the template here gained the `xprs-core` srclib, its checkout of
  `.core-commit` and `cp -r $$xprs-core$$ ../core`, but fdroiddata never got
  them: it has no `srclibs/xprs-core.yml`, and `checkupdates` copies the last
  build blocks, which do not copy core in, so `flutter pub get` fails on any
  auto-added version from 1.5.0 on. The fix is a merge request adding
  `srclibs/xprs-core.yml` and the v1.6.0 blocks rendered by
  `tool/fdroid_recipe.py` (then later versions copy blocks that carry core).
  Opened as fdroiddata !56389 (https://gitlab.com/fdroid/fdroiddata/-/merge_requests/56389,
  branch `xprs-1.6.0-core` on the fork). Its pipeline 3042452703 passed every
  job: `fdroid build` built 4005951-3 and matched each to the release APK with
  the allowed signer. (`rewritemeta` first failed on `binary:` URLs over 80
  columns; `tool/fdroid_recipe.py` now wraps them.) This is the rule of
  section 7 that was missed: **a change to the build steps goes into
  fdroiddata in the same breath as into the template.**
* **2026-11-18: v1.11.0 by hand.** F-Droid still offered 1.6.0: the
  `checkupdates` bot, busy with other apps the same day, had not touched this
  recipe since 2026-11-07, so tags v1.7.0 to v1.10.0 were never added. v1.11.0
  went in as fdroiddata !57991 (https://gitlab.com/fdroid/fdroiddata/-/merge_requests/57991,
  branch `xprs-1.11.0` on the fork, committed through the GitLab commits API
  with `start_project` = fdroiddata so no clone was needed): the three blocks
  rendered by `tool/fdroid_recipe.py`, appended, and `CurrentVersion` moved;
  nothing else in the file differed. release.yml run 44276405988 had passed
  `verify_apks` for all three. Its first pipeline failed `fdroid build` and
  `git redirect` on "srclib xprs-zx not found": the template gained the
  `xprs-zx` srclib on 2026-11-09 (commit e4a22ef, first in v1.7.0) and
  fdroiddata never got `srclibs/xprs-zx.yml`, the same miss as xprs-core
  before it and the likely reason the bot stopped. The file was added to the
  MR. **A new srclib in `fdroid/srclibs/` means an fdroiddata MR the same
  day.** The second pipeline built 4007081 and 4007082 and then failed 4007083
  on `cp: Permission denied`: `../../x1watt/zx` lies outside the build dir, so
  it survives between the ABI builds of one job. The recipe now runs
  `rm -rf ../../x1watt/zx` first (template commit b11f95f and the MR). The
  third pipeline hit the fork's 1 h job limit during the x86_64 build; the
  fork's `build_timeout` was raised to 3 h (GitLab's shared-runner maximum)
  and the job retried. Pipeline 3083409706 then went green: all three ABIs
  matched the reference binaries, in about 33 min. **A fresh fork needs
  `build_timeout` raised before its first pipeline.**
* **2026-11-20: why F-Droid still showed 1.6.0, and v1.12.0 by hand.** Three
  separate causes:
  1. **The bot skips the app every day.** Its MR !56668 (v1.7.0, opened
     2026-11-10) failed to build (no `xprs-zx` srclib), and `linsui` labelled
     it "waiting-for-upstream" and linked GitHub issue #2 ("Can you add them as
     git submodule?", unanswered). While that MR's branch `com.xprs.app`
     exists in `fdroid/checkupdates-bot-fdroiddata`, `checkupdates` logs
     "...checkupdate failed for com.xprs.app : Open merge request with human
     edits, skipped." on every daily run (checkupdates-runner, job "10/20" is
     the batch holding `com.xprs.app`). So **no tag is picked up automatically
     until a maintainer closes !56668 and deletes that branch**; that is asked
     in !58321.
  2. **v1.11.0 missed the build cycle.** !57991 merged 2026-11-18 13:28 UTC;
     the build cycle running since 2026-11-17 23:36 UTC was started from
     fdroiddata `88c5fa1` (2026-11-17 17:34), 115 commits earlier. v1.11.0 is
     built in the NEXT cycle, then published. (`running.json` → `fdroiddata.
     commitId` says which recipe a cycle builds.)
  3. **v1.12.0 added a srclib again.** `xcc` (the bundled C compiler, template
     commit 575fe27) was not in fdroiddata, the third time after `xprs-core`
     and `xprs-zx`. v1.12.0 went in as fdroiddata !58321
     (https://gitlab.com/fdroid/fdroiddata/-/merge_requests/58321, branch
     `xprs-1.12.0` on the fork, commits API as for v1.11.0) with
     `srclibs/xcc.yml`. `release.sh` now warns when a file in `fdroid/srclibs/`
     is missing from fdroiddata master.

  Issue #2 answered the same day: the dependencies became submodules
  (section 7), from 1.12.1 on. That release's recipe has to reach fdroiddata
  by hand once, since the bot copies the old srclib steps; after it, the bot
  copies steps that name no dependency.
* **2026-11-20 10:03 UTC:** `licaon-kter` merged !58321 (v1.12.0, squashed)
  and closed !56668. The bot's `com.xprs.app` branch was still there, so
  issue #2 asks for it to be deleted. v1.12.1's recipe is fdroiddata !58325
  (https://gitlab.com/fdroid/fdroiddata/-/merge_requests/58325), rebuilt on
  master after the squash made the stacked branch conflict: **a follow-up MR
  is based on master after the previous one merges, not stacked on it.**
* **2026-11-28: only stable tags.** From 1.15.0 the app's versions are
  numbers only (releases.md section 4): `X.Y.0` is stable, `X.Y.Z` with Z
  above 0 a beta. The recipe followed every `vX.Y.Z` tag, which the
  `-beta.N` label used to keep betas out of; `UpdateCheckMode` became
  `Tags ^v\d+\.\d+\.0$` in the template and, as one line, in fdroiddata
  !59576 (https://gitlab.com/fdroid/fdroiddata/-/merge_requests/59576,
  branch `xprs-stable-tags` on the fork, commits API). `linsui` merged it
  the same day (5e0e8c4f), so betas from 1.15.1 on stay out of F-Droid. The
  `checkupdates` job of the merge request went red only because it found
  1.15.0 waiting; every other job passed. Before the merge the bot had
  already taken v1.14.3 under the old pattern, so F-Droid goes from 1.14.3
  to 1.15.0.

## 3. Following the review

### 3.1 Reading the maintainers' feedback

The maintainers (for geogram they were `linsui` and `licaon-kter`) comment on
the merge request. GitLab emails every comment to the `brito500` account's
address, maxbrito@pm.me. There are three ways to read the thread.

**In the browser.** Open the merge request link above while logged in as
`brito500`. Logged out, GitLab may hide the discussion.

**From the command line, with the GitLab token.** The token for `brito500`
(scopes `api` and `write_repository`, expiring 2027-09-09) is stored in
`~/.config/gitlab-token`, mode 600. Always read it from the file and never
print it:

```sh
T=$(cat ~/.config/gitlab-token)
MR=https://gitlab.com/api/v4/projects/36528/merge_requests/48456   # 36528 = fdroid/fdroiddata

# State, labels, number of comments, and the latest pipeline:
curl -s -H "PRIVATE-TOKEN: $T" $MR | python3 -c "import json,sys; d=json.load(sys.stdin); \
  print(d['state'], d['labels'], d['user_notes_count'], (d.get('head_pipeline') or {}).get('status'))"

# Every comment, oldest first (system notes are label and status changes):
curl -s -H "PRIVATE-TOKEN: $T" "$MR/notes?sort=asc&per_page=100" | python3 -c "import json,sys; \
  [print(n['author']['username'], n['created_at'][:16], n['body']) for n in json.load(sys.stdin) if not n['system']]"

# Review threads, including comments attached to lines of the recipe and
# "suggestion" blocks, with their resolved state:
curl -s -H "PRIVATE-TOKEN: $T" "$MR/discussions?per_page=100" | python3 -m json.tool | less
```

**The issue bot.** F-Droid's issuebot (https://gitlab.com/fdroid/issuebot)
posts a report on the merge request once a maintainer runs it (the template
says contributors may trigger it manually, but not repeatedly). It lists what
the scanner found and what the app connects to. Read it like any other
comment.

### 3.2 Checking the pipelines

A merge request from a fork runs its CI in the fork:

```sh
P=https://gitlab.com/api/v4/projects/brito500%2Ffdroiddata
curl -s -H "PRIVATE-TOKEN: $T" "$P/pipelines?ref=com.xprs.app&per_page=5" | python3 -c "import json,sys; \
  [print(p['id'], p['status'], p['web_url']) for p in json.load(sys.stdin)]"
curl -s -H "PRIVATE-TOKEN: $T" "$P/pipelines/<id>/jobs" | python3 -c "import json,sys; \
  [print(j['id'], j['name'], j['status']) for j in json.load(sys.stdin)]"
curl -s -H "PRIVATE-TOKEN: $T" "$P/jobs/<job id>/trace" | tail -100    # a job's log
```

The job that matters most is `fdroid build`. It runs the same
`fdroid build --on-server` as section 6.

### 3.3 Answering, and changing the recipe

To reply on a thread, use the browser, or the API:

```sh
curl -s -X POST -H "PRIVATE-TOKEN: $T" --data-urlencode "body=..." \
  "$MR/discussions/<discussion id>/notes"
```

When a maintainer asks for a recipe change, edit the branch and push it; the
merge request updates itself:

```sh
git clone https://gitlab.com/brito500/fdroiddata.git && cd fdroiddata
git remote add upstream https://gitlab.com/fdroid/fdroiddata.git
git checkout com.xprs.app
# edit metadata/com.xprs.app.yml, test it (section 6), then:
git commit -am "com.xprs.app: <what changed>"
git -c credential.helper= \
    -c 'credential.helper=!f() { echo username=oauth2; echo "password=$(cat ~/.config/gitlab-token)"; }; f' \
    push https://gitlab.com/brito500/fdroiddata.git com.xprs.app
```

Commits in the fork are authored as `Max Brito <maxbrito@pm.me>`, the identity
the geogram submission used. Do not rebase the branch unless there is a
conflict (the template asks for this). When a change needs new app code, cut a
release first and point the build entry at the new release commit.

## 4. The merge request, as submitted

The description follows fdroiddata's "App inclusion" template and lives on
the merge request itself; the three files it adds are the recipe and srclibs in
section 7, on the fork's `com.xprs.app` branch. (GitLab drops quick actions such
as `/label` from a description created through the API, and only maintainers
can set labels anyway.) The main points: the author is submitting; everything is built
from source (the Flutter app, the Rust WebAssembly runtime, every bundled wapp
module, and dav1d); there are no Play Services, no DependencyInfoBlock, and no
self-updater; Flutter is pinned in the repository; it lists the network hosts;
and it was tested on the buildserver image.

Two template items were left open at first. **Reproducible builds** was
declined, and `licaon-kter` asked why on 2026-09-11. The answer was to adopt
them (section 5), which also settled the second item, **per-ABI APKs**: the
first submission built one universal APK (arm64, arm and x86_64, 134 MB), the
reproducible recipe builds one APK per ABI, about 45 MB each.

## 5. Reproducible builds and the release key

**What F-Droid does.** For each build entry, F-Droid runs the recipe on its
buildserver, downloads the APK the entry's `binary:` URL names (our GitHub
release asset), and calls `common.verify_apks`: it strips any signature from
its own build, copies our APK's signature onto it with apksigcopier, and runs
apksigner on the result. If that verifies, the two APKs are the same bytes, and
F-Droid publishes ours. The certificate must also be the one
`AllowedAPKSigningKeys` names. A mismatch fails the build, and that version is
not published until it is fixed.

**How our APKs are made to match.** Not by imitating F-Droid's environment,
but by using it. `release.yml` builds each Android APK inside F-Droid's
buildserver image (`registry.gitlab.com/fdroid/fdroidserver:buildserver-trixie`)
with fdroidserver itself, from the recipe `tool/fdroid_recipe.py` renders for
the release commit: `fdroid/buildserver-build.sh` repeats the steps of the
`fdroid build` job in fdroiddata's `.gitlab-ci.yml`. The app is therefore
cloned and built by the same tool, as the same user, at the same path
(`/home/vagrant/build/com.xprs.app`), with the same Debian packages, Flutter,
NDK and Rust as F-Droid's own build. The script then signs the APK with
apksigner and runs F-Droid's `verify_apks` on the pair before the release gets
it.

What else had to line up:

* **The same sources.** `pubspec.yaml` depends on `../reticulum-dart` and
  `../core` by path, both depend on zx (`x1watt/zx`, the stores' database) at
  `../../x1watt/zx`, and the bundled wapps are rebuilt from `xprs-dev/apps`.
  `release.sh` pins them by commit in the release itself
  (`.reticulum-dart-commit`, `.core-commit`, `.zx-commit`, `.wapps-commit`),
  and the recipe checks those commits out (zx is the `xprs-zx` srclib, copied
  to `../../x1watt/zx`). It refuses to
  release while a sibling repository's HEAD is not on its `origin/main`.
* **The same version.** Tag builds keep the `+N` `release.sh` wrote into
  `pubspec.yaml`. (CI used to rewrite it to the commit count, which was one
  more.)
* **One versionCode scheme everywhere.** Each per-ABI APK is N x 10 plus an
  ABI digit: armeabi-v7a 1, arm64-v8a 2, x86_64 3
  (`android/app/build.gradle.kts`, and `VercodeOperation` in the recipe), with
  the ABI digit lowest, as F-Droid asks. `release.sh` adds a base of 400,000
  to the commit count so the codes stay above the two schemes used before
  (Flutter's digit x 1,000 + N, then digit x 1,000,000 + N in v1.2.17).
  Flutter's own scheme would also collide across ABIs once N reaches 1,000.
* **Signing that leaves the layout alone.** `apksigcopier` rebuilds F-Droid's
  APK entry by entry exactly as Gradle wrote it and pastes our signing block
  on. A plain `apksigner sign` re-pads every stored entry and adds a v1 JAR
  signature, and the copied signature then fails even between identical
  builds. The release is signed with `--alignment-preserved
  --v1-signing-enabled false` (minSdk 24 needs no v1).
* **No clock in the output.** Two builds of one commit first differed only
  inside `mp4player.wapp`: `tool/build_bundled_wapps.py` wrote its `licenses/`
  entries with the current time. They now keep their old entry or take
  `SOURCE_DATE_EPOCH`.
* **No reference APK while making it.** A recipe with `binary:` makes `fdroid
  build` download the published APK and compare. The release build is the one
  producing it, so it renders the recipe with `--no-binary`.

**The release key.** Until v1.2.16 every release was signed by the CI
runner's throwaway debug key: the keystore secrets `release.yml` reads were
never set, so each release had a different certificate and none could update
the one before. The XPRS release key was created on 2026-09-11:

* certificate SHA-256
  `2a4b4625895e700839415a81c091d949699167abe03c22794376d18f2f7ec2d2`
  (`AllowedAPKSigningKeys` in the recipe), RSA 4096, valid 10,000 days;
* the keystore is `~/.secrets/xprs/xprs-release.jks` on the developer's
  machine, and its passwords are in
  `~/.secrets/xprs/xprs-release-keystore.secrets.txt` next to it;
* GitHub holds it as the `xprs-dev/app` secrets `ANDROID_KEYSTORE_BASE64`,
  `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`.

**Keep an offline backup of both files.** A lost key can never be replaced:
Android refuses an update signed by any other key, and F-Droid pins this
certificate.

**Checking a build by hand.** `release.yml` can be run on any branch
(`gh workflow run release.yml -R xprs-dev/app --ref <branch>`); without a tag it
builds and signs but publishes nothing. Its `commit` input rebuilds an older
commit instead of the branch head. Each ABI's artifact holds the signed APK and,
in `unsigned/`, the build as F-Droid would see it. Two builds of one commit, on
different machines, match when F-Droid's own check passes:

```sh
PYTHONPATH=$fdroidserver python3 -c "import sys, tempfile; \
  from fdroidserver import common; common.config = common.read_config(); \
  print(common.verify_apks(sys.argv[1], sys.argv[2], tempfile.mkdtemp()) or 'identical')" \
  <signed.apk> <other-build-unsigned.apk>
```

## 6. Testing a recipe locally

Test every recipe change before pushing it, exactly the way fdroiddata's CI
does. This caught six failures before the first submission.

```sh
# a shallow clone of fdroiddata, with the recipe and srclibs copied in
git clone --depth 1 https://gitlab.com/fdroid/fdroiddata.git && cd fdroiddata
# the long-lived buildserver container (1.6 GB image)
docker run -d --name fdroidtest --memory=10g --cpus=4 \
    -v $PWD:/fdroiddata -v ~/code/xprs:/xprs:ro \
    registry.gitlab.com/fdroid/fdroidserver:buildserver-trixie sleep infinity
```

`fdroid/buildserver-build.sh` does the whole build, the same one `release.yml`
runs. Render the recipe for a local commit, with the app and the XPRS srclibs
pointing at the local clones so unpushed commits work, and run it (the first
run sets the container up; `SKIP_SETUP=1` skips that on later runs):

```sh
python3 tool/fdroid_recipe.py --out ../fdroiddata/rb-recipe --repo /xprs/app \
    --srclib-repo xprs-wapps=/xprs/apps --srclib-repo xprs-reticulum-dart=/xprs/reticulum-dart
~/bin/android-build-locked docker exec -e BUILD=com.xprs.app:$(python3 tool/fdroid_recipe.py --print-vercode arm64-v8a) \
    -e RECIPE=/fdroiddata/rb-recipe -e OUT=/fdroiddata/rb-out -e LOW_MEMORY=1 \
    fdroidtest bash /xprs/app/fdroid/buildserver-build.sh
```

The APK lands in `rb-out/unsigned/`. `LOW_MEMORY=1` gives Gradle a small heap
(`org.gradle.jvmargs=-Xmx1536m`, two workers, Kotlin in-process), otherwise the
host's earlyoom kills Gradle; it does not change the output. The build lock
matters here like for every heavy build.

For the recipe itself, run lint and rewritemeta from `/fdroiddata` as
`vagrant` with `HOME=/home/vagrant` and fdroidserver on the path:

```sh
fdroid lint com.xprs.app            # local paths make it complain only that URLs are not https
fdroid rewritemeta com.xprs.app     # normalises the layout; CI checks it
```

Check the APK with `python3 tool/fdroid_scan.py <apk>` and `aapt2 dump
badging <apk>` (the versionCode).

## 7. The recipe

The recipe lives in this repository as a template, `fdroid/com.xprs.app.yml`.
Its only srclibs are fdroiddata's own `flutter` and `dav1d`.

**Since 1.12.1 the source dependencies are git submodules** under `deps/`
(`reticulum-dart`, `core`, `zx`, `apps` and `xcc`, as fdroiddata asked in
GitHub issue #2). Until 1.12.0 each was a srclib named in the build steps
(`xprs-reticulum-dart`, `xprs-core`, `xprs-zx`, `xprs-wapps`, `xcc`), and
every new one broke F-Droid's automatic updates, because `checkupdates`
copies the last build blocks and fdroiddata lacked the new srclib (section
2). Now the recipe says `submodules: true` and its prebuild runs
`sh tool/fdroid_deps.sh`, which clones each submodule to the path the build
expects (`../reticulum-dart`, `../core`, `../../x1watt/zx`, `../apps`,
`../xcc`), refuses one whose gitlink differs from its `.*-commit` pin file,
and removes `deps/`. Which dependencies exist and where they go is decided
in that script, inside the release, so **the recipe's steps carry to the
next version unchanged**. A development tree uses the sibling checkouts and
leaves `deps/` empty; `release.sh` writes the gitlinks without a checkout.

The C compiler the app bundles for wapps (`assets/compiler/cc.wasm` and
`usr.zip`) is removed by `rm:` and rebuilt from `../xcc` like the bundled
wapps; two builds of it are byte for byte the same. The one build block uses
placeholders (`@ABI@`, `@VERSION@`, ...); `tool/fdroid_recipe.py` turns it
into one block per ABI for a release:

```sh
python3 tool/fdroid_recipe.py --version 1.2.18 --code 400385 --commit <release commit> \
    > metadata/com.xprs.app.yml       # in the fdroiddata checkout; then rewritemeta
```

Without arguments it takes the version from `pubspec.yaml` and the commit from
HEAD. `release.yml` renders it the same way for every build, so **a change to
the build steps must go into this template and into fdroiddata together**:
F-Droid's auto-update copies its own last build blocks, and a release built from
different steps than F-Droid's will not reproduce. The rendered arm64 block
(the other two differ only in the ABI names and the versionCode digit):

```yaml
  - versionName: 1.12.1
    versionCode: <N x 10 + 2>
    commit: <release commit>
    submodules: true
    sudo:
      - apt-get update
      - apt-get install -y make clang-19 lld-19 llvm-19 wasi-libc libclang-rt-19-dev-wasm32
        libc++-19-dev-wasm32 libc++abi-19-dev-wasm32 meson ninja-build python3 rustup
        gcc libc-dev
    output: build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
    binary: https://github.com/xprs-dev/app/releases/download/v%v/xprs-%v-android-arm64-v8a.apk
    srclibs:
      - flutter@stable
      - dav1d@1.4.3
    rm:
      - artwork
      - assets/compiler/cc.wasm
      - assets/compiler/usr.zip
      - assets/editor/app-creator/app.wasm
      - desktop
      - ios
      - linux
      - macos
      - web
      - windows
    prebuild:
      - flutterVersion=$(cat .flutter-version)
      - '[[ $flutterVersion ]]'
      - git -C $$flutter$$ checkout -f $flutterVersion
      - sh tool/fdroid_deps.sh
      - export PUB_CACHE=$(pwd)/.pub-cache
      - $$flutter$$/bin/flutter config --no-analytics
      - $$flutter$$/bin/flutter pub get --enforce-lockfile
    scandelete:
      - .pub-cache
    build:
      - WASI_SYSROOT=/usr WASM_CLANG=clang-19 WASM_CLANGXX=clang++-19 WASM_AR=llvm-ar-19
        DAV1D_SRC=$$dav1d$$ python3 tool/build_bundled_wapps.py ../apps
      - XCC_SRC=../xcc sh tool/build_compiler.sh ../apps
      - rustup default 1.89.0
      - rustup target add aarch64-linux-android
      - export PUB_CACHE=$(pwd)/.pub-cache
      - $$flutter$$/bin/flutter build apk --release --split-per-abi --target-platform=android-arm64
        --dart-define=AUTO_UPDATE_CHECK=false
    ndk: r28c
```

and after the three blocks:

```yaml
AllowedAPKSigningKeys: 2a4b4625895e700839415a81c091d949699167abe03c22794376d18f2f7ec2d2

AutoUpdateMode: Version
UpdateCheckMode: Tags ^v\d+\.\d+\.\d+$
VercodeOperation:
  - '%c * 10 + 1'
  - '%c * 10 + 2'
  - '%c * 10 + 3'
UpdateCheckData: pubspec.yaml|version:\s.+\+(\d+)|.|version:\s(.+)\+
CurrentVersion: 1.2.18
CurrentVersionCode: 4003853
```

What each part is for, and what taught it:

* **`.flutter-version`** in this repository names the Flutter release F-Droid
  builds with; prebuild checks it out of `flutter@stable`. Bump the file when
  upgrading Flutter. (Geogram review.)
* **The `deps/` submodules and the `.*-commit` pin files** name the same
  commits: `release.sh` writes both, `release.yml` fails a tag where they
  differ, and `tool/fdroid_deps.sh` refuses to build one. The pin files are
  what the Linux and Windows jobs fetch (`tool/ci_fetch_siblings.sh
  --pinned`) and what the compiler build reads; the submodules are what
  F-Droid checks out. A new dependency is a new submodule, a new pin file,
  a line in `release.sh` and a line in `tool/fdroid_deps.sh`, all in this
  repository: no fdroiddata change.
* **`commit:` is the release commit's hash**, not the tag. The tag is how
  `UpdateCheckMode` finds new releases. (Geogram review.)
* **One block per ABI**, each building one split APK with its own versionCode.
  `VercodeOperation` derives the three from the `+N` in `pubspec.yaml`, and
  `binary:` names our signed APK of that ABI (section 5).
  `AllowedAPKSigningKeys` is the XPRS release certificate.
* **No DependencyInfoBlock.** `android/app/build.gradle.kts` sets
  `dependenciesInfo { includeInApk = false; includeInBundle = false }`.
  Otherwise the Android Gradle plugin adds a signing block that lists the
  dependencies, encrypted with Google's public key. (Geogram review.)
* **The self-updater stays**, with `REQUEST_INSTALL_PACKAGES`: F-Droid ships
  our APK, so it cannot differ from the direct download. An F-Droid install
  defaults to "Updates only from F-Droid" (section 1). The first submission
  compiled it out with `--dart-define=SELF_UPDATE=false` and deleted the
  permission with `sed`; the define still exists for anyone repackaging XPRS.
* **`--dart-define=AUTO_UPDATE_CHECK=false`** is on the build line since
  2026-10-15 (section 1): no automatic updates where Android names no
  installer. The define must stay on every store build, and it reaches the
  release pipeline through the same template.
* **The dependencies are cloned next to the app**, because `pubspec.yaml`
  (and core's) depend on them by path. A clone, not a move: a submodule's
  `.git` is a relative pointer, and the wapp and compiler builds run git in
  their sources (the reproducible timestamp, the pinned headers).
* **The scanner refuses any WebAssembly file** in the source tree, and it runs
  after `prebuild`. The committed App Creator module is therefore deleted with
  `rm:`, and every bundled wapp module is rebuilt in `build:`, after the scan,
  by `tool/build_bundled_wapps.py` with Debian's clang and wasi-libc. The
  modules inside `.wapp` packages (zip files) are not flagged, and the same
  step replaces them.
* **The scanner refuses any archive**, a `.gz` included. The first v1.2.28
  release build failed on `assets/web_chat/chat_page.html.gz` ("Found gzip
  file archive"), so the web chat page is bundled as plain HTML and the share
  server gzips it when it starts. Check anything new under `assets/` with
  `file` before a release: text only, apart from the `.wapp` packages.
* **`gcc` and `libc-dev`** are needed because cargo compiles its build scripts
  for the host.
* **Rust** comes from Debian's `rustup` package, pinned to 1.89.0 (the
  version the wasm_run lockfiles were resolved for). The Gradle task
  `cargoBuildWasmRun` compiles `libwasm_run_dart.so` for the ABI being built.

## 8. Releasing through F-Droid

`release.sh` does everything the F-Droid side needs:

* it tags `vX.Y.Z` and writes `version: X.Y.Z+<commit count>` into
  `pubspec.yaml`, so every versionCode rises;
* it pins `../reticulum-dart`, `../core`, `../../x1watt/zx` and `../apps` by
  commit (all must be pushed), in the `.*-commit` files and as the `deps/`
  submodules, and sets `deps/xcc` to `.xcc-commit`;
* it copies the release's changelog to the three per-ABI names F-Droid looks
  for (`changelogs/4003851.txt`, `4003852.txt`, `4003853.txt`).

The tag starts `release.yml`, which builds, signs and verifies the three APKs
in the buildserver image and attaches them to the GitHub release. Once the
merge request is merged, F-Droid's `checkupdates` finds the tag, reads N from
`pubspec.yaml`, adds three build blocks by copying the last ones with the new
version and commit, builds them, and publishes our APKs when they match.

For each release:

1. Write the release notes to
   `fastlane/metadata/android/en-US/changelogs/<N>.txt` (500 characters at most)
   **before** running `release.sh`. N is the commit count including that
   commit, `$(( $(git rev-list --count HEAD) + 1 ))`; if other commits land
   first, `release.sh` still finds the file (the one changelog added since the
   last tag) and renames it.
2. Keep `.flutter-version` equal to the Flutter the app builds with.
3. Run `python3 tool/build_bundled_wapps.py ../apps --check` (every bundled
   module must match its source build) and, after dependency bumps,
   `python3 tool/fdroid_scan.py` on a release APK. See section 9.
4. After `release.yml` has finished, check that its Android jobs printed
   `verify_apks: signed APK matches the F-Droid build`. If F-Droid later fails
   to reproduce a version, its build log (linked from the app's page on
   https://monitor.f-droid.org) shows the difference.

## 9. The audit behind the submission

Every network host the Android binary can reach, and every non-free piece
inside it. The audit scans the **built APK**, not the source: constants that
survive into `libapp.so`, and blobs that dependencies bring in, never show up
in a search over `lib/`. Both cases occurred here, twice.

```sh
~/bin/android-build-locked flutter build apk --release --split-per-abi
python3 tool/fdroid_scan.py build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

`tool/fdroid_scan.py` lists URL hosts in every file (inside every bundled
`.wapp` too), bare `host:port` names in `libapp.so` and the wapps, the native
libraries, and any `github.com` URL. It exits 1 on proprietary classes in the
dex (Play Services, Firebase, ML Kit, ...) or a native executable inside a
wapp. `test/bundled_wapps_no_executables_test.dart` keeps native executables
out of `assets/wapps/` in CI.

### 9.1 What was fixed

**Google Play Services, removed (was `NonFreeDep`).** `geolocator_android`
depended on `com.google.android.gms:play-services-location`, the only Google
Play code in the APK. It is vendored in `third_party/geolocator_android`
without its Fused client and without the dependency; location comes from the
platform `LocationManager`. See `third_party/geolocator_android/README.xprs.md`.

**`api.ipify.org`, removed.** The vendored BitTorrent engine
(`third_party/dtorrent_task_v2`) asked `api.ipify.org` for the device's public
IP every time a torrent or a metadata download started, telling a third party,
unprompted, that this address runs a torrent client. Trackers and the peers'
extended handshake (`yourip`) already report the address, so the lookup and
the `dart_ipify` dependency are gone.

**`libwasm_run_dart.so` is built from source, with no GitHub download.**
`wasm_run_flutter` registered `WasmRunFlutterNative.registerWith()` at every
app start, and whenever the bundled library failed to load it downloaded a
prebuilt library from `github.com/juancastillo0/wasm_run/releases` and loaded
it. Separately, the Android and Linux builds downloaded that prebuilt library
(compiled in 2023 on a macOS CI runner) on every clean build. Now
`third_party/wasm_run` has no downloader, and the vendored
`third_party/wasm_run_flutter` compiles the Rust crate with cargo (a Gradle
task per ABI on Android, a CMake target on Linux), pinned to the versions
upstream shipped: wasmtime 14.0.4 on 64-bit, wasmi 0.31.2 on 32-bit,
flutter_rust_bridge 1.82.4, with committed lockfiles and `--locked`. The
exported symbols match the old library exactly, and the arm64 build is now
16 KB page-aligned. See `third_party/wasm_run_flutter/README.xprs.md`.

**The AI Robot is gone from the core.** The wapp editor's Robot tab carried
presets for `api.openai.com`, `api.anthropic.com` and `api.deepseek.com`. AI
has no place in the core app; a wapp can offer it, installed by the user's
choice. `lib/ai/`, the Robot screen, `HttpTransport.postStream` and the stored
`ai.*` preferences (a plaintext API key among them) are deleted.

**mp4player's desktop binaries are out of the APK.** The bundled
`mp4player.wapp` carried static ffmpeg for Linux and Windows (21 MB of
executables a phone can never run) and its whole `vendor/` tree. The full
package now lives in `desktop/wapps/`, installed only by the Linux and Windows
bundles; `assets/wapps/` carries the same release without `bin/` and
`vendor/`.

**Every bundled wasm module builds from source.** `tool/build_bundled_wapps.py
<wapps-checkout>` rebuilds each `app.wasm` and `tests.wasm` from
`xprs-dev/apps` and swaps it into its package; `--check` only compares. A
clean wasi-sdk build reproduces every bundled module byte for byte (after
fixing `functionalities`, which shipped the Tester's module with no source, a
stale pre-rename App Creator build, and FDK-AAC's build-date stamps, now
pinned with `SOURCE_DATE_EPOCH`). The wapps' `sdk/toolchain.mk` also accepts
Debian's clang and wasi-libc (`WASI_SYSROOT=/usr`), and mp4player's dav1d is
compiled from dav1d 1.4.3 source (`make dav1d DAV1D_SRC=...`). On Debian
trixie, all 17 modules and dav1d build and reproduce themselves byte for byte.
bookworm's wasi-libc is too old for mp4player.

**FDK-AAC replaced by Android's PacketVideo decoder (Apache-2.0).** FDK-AAC's
licence grants no patent rights; Fedora classifies it as not allowed and
Debian keeps it out of main. mp4player now decodes AAC-LC, HE-AAC and HE-AACv2
with the decoder Android shipped before FDK (AOSP `android-4.1.2_r2.1`). It
needs `-fno-strict-aliasing` (without it clang's wasm output is garbage) and
one patch so Parametric Stereo does not assume 32-bit pointers. On 21 streams
it matches fdk-aac 2.0.3 at 64-75 dB SNR. The one loss is AAC with more than
two channels (5.1), which now plays without sound. Every `.wapp` carries
`licenses/` with the notices of the code linked into it. See
`mp4player/vendor/pvaac/README.xprs.md` in the wapps repository.

**One licence: BSD-3-Clause**, copyright "Max Brito and XPRS contributors", in
every XPRS repository. The app and wapps had none, which F-Droid would have
refused. Vendored third-party code keeps its own licence, listed in each
README.

**Earlier rounds:** `mobile_scanner` (ML Kit, with a proprietary native
library) was removed with the CAMERA permission; the default map tiles moved
from Esri's `server.arcgisonline.com` to `tile.openstreetmap.org`; and
`install.wapp` no longer rewrites `github.com` URLs (the default catalog is a
Reticulum address).

### 9.2 Hosts that remain

**Contacted with no user action** (a fresh install, default settings, after a
profile is created; before that the app opens no sockets at all):

| Host | Purpose |
|---|---|
| `rns.wisco.network`, `rns.birdsnet.com.br`, `sydney.reticulum.au`, `use.inertia.chat` (all `:4242`) | Community Reticulum TCP hubs, tried in order until one answers. Editable in Settings; `rns.autoStart` turns the node off. |
| `xprs.dev` (`/updates/*.json`, then `/downloads/...`) | The update feed, and an update's files when no station holds them, when the user opens Updates. Also checked every six hours by the desktop builds and by an Android install that did not come from an F-Droid client (section 1); never by an F-Droid install. xprs.dev is our site, served by GitHub Pages; the app never contacts github.com. |

Watched for 100 seconds after creating a profile, the desktop build opened only
a UDP listener on port 4242 (the LAN transport) besides the update feed. NOSTR
is off by default (`nostr.enabled`), and I2P is off (`i2p.enabled`).

**Contacted when the user uses a feature:**

| Host | When |
|---|---|
| `f-droid.org` (`/api/v1/packages/com.xprs.app`) | Updates is opened with "Updates only from F-Droid" on (the default for an install from F-Droid): which version F-Droid publishes. There is no start-up check in that mode; the F-Droid client notifies about updates itself. |
| `tile.openstreetmap.org`, `nominatim.openstreetmap.org` | A map is shown, or a place is searched. |
| `router.bittorrent.com`, `router.utorrent.com`, `dht.transmissionbt.com` (`:6881`) | DHT bootstrap, when a torrent starts. |
| `tracker.opentrackr.org`, `open.demonii.com`, `exodus.desync.com`, `tracker.torrent.eu.org` | Default open trackers added to a torrent. |
| `blossom.primal.net`, `nostr.download` | Blossom blob servers: a picture or file attached to an outgoing message is uploaded there, so a recipient on another network can fetch it. Not gated by the NOSTR switch. |
| `relay.damus.io`, `nos.lol`, `relay.nostr.band`, `relay.primal.net`, `purplepag.es` | NOSTR relays, only if the user turns NOSTR on. |
| `reseed.i2p-projekt.de`, `reseed.stormycloud.org`, `reseed.diva.exchange`, `banana.incognet.io`, `i2pseed.creativecowpat.net`, `reseed-fr.i2pd.xyz`, `reseed.onion.im` | Standard I2P reseeds, only if the user turns I2P on. |
| `ice1.somafm.com` (in `mp4player.wapp`) | Three seeded demo radio streams, over plain http. |

**Never contacted:** `github.com`. Build-time downloads from it are gone
(section 9.1), and since 2026-09-11 the update feed's files are on
xprs.dev/downloads instead of GitHub releases. The `https://xprs.dev/circle/...`
deep link is an intent filter, not a request.

**A question a reviewer may ask:** the Reticulum hubs run the Python
reference implementation, whose "Reticulum License" is MIT with added use
restrictions, not an OSI licence. XPRS speaks the protocol with its own Dart
implementation (`reticulum-dart`), and every hub is replaceable in Settings.

### 9.3 Strings that are not network calls

| String | Where | Why it is inert |
|---|---|---|
| `github.com/flutter/flutter/issues`, `github.com/dart-lang/sdk/...` | `libflutter.so` | Engine error text |
| `github.com/Baseflow/flutter-permission-handler/issues`, `github.com/flutter/flutter/issues/165510` | `classes.dex` | Exception messages |
| `github.com/bytecodealliance/wasmtime/issues/...` | `libwasm_run_dart.so` | wasmtime panic text, compiled from source |
| `github.com`, `raw.githubusercontent.com` | `install.wapp:main.c` | A comment recording that the rewriter is gone |
| `schemas.android.com`, `www.w3.org`, `www.apache.org`, `android.googlesource.com`, `developers.google.com/tink`, `issuetracker.google.com`, `docs.flutter.dev`, `dartbug.com`, `youtrack.jetbrains.com`, `bytecodealliance.org`, `docs.rs` | toolchain and runtime | XML namespaces, licence headers and documentation links |
| `blossom.example.com`, `relay.example.com`, `rns.example.net`, `yourdomain.com` | `libapp.so`, `mail.wapp` | Placeholder hints in text fields |

The dex is free of Firebase, Play Services, Google Analytics, Crashlytics and
any advertising or tracking SDK. `com.google.crypto.tink` (Apache-2.0, pulled
in by `flutter_secure_storage`) is free software. The native libraries are
`libapp.so`, `libflutter.so`, `libwasm_run_dart.so` (built from source),
`libsqlcipher.so` (`net.zetetic:sqlcipher-android` from Maven Central, BSD),
`libdartjni.so` and `libdatastore_shared_counter.so` (AndroidX).

### 9.4 Permissions worth explaining

`INTERNET`, `ACCESS_NETWORK_STATE`, `BLUETOOTH_*` and `ACCESS_FINE_LOCATION`
(the BLE mesh: Android ties BLE scanning to location, and `BLUETOOTH_SCAN` is
declared `neverForLocation`), `READ/WRITE/MANAGE_EXTERNAL_STORAGE` (identity
backup and shared files), `FOREGROUND_SERVICE*` (the mesh and Reticulum node
must survive screen-off), `RECEIVE_BOOT_COMPLETED` (restart the node after a
reboot), `NEARBY_WIFI_DEVICES` and the Wi-Fi state permissions (the LAN
transport), and `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` (the node is a
long-running relay). `REQUEST_INSTALL_PACKAGES` is the in-app updater's; an
install from F-Droid leaves updates to F-Droid by default (section 1).
