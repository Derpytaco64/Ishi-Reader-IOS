# Ishi Reader for iOS — port plan (CI-only, no Mac)

## Context

`Ishi-Reader Android` is a ~24,560-line Kotlin/Compose client for a self-hosted
[Ishi-Read](https://github.com/Derpytaco64/Ishi-Read) server. There is no iOS client, and the
mobile web experience on the Ishi-Read site is poor — the same reason the Android app exists.

The goal is a native iOS client at **full feature parity** with the Android app, distributed as an
**unsigned IPA** that users install through SideStore (which re-signs on-device with a free Apple
ID, so no paid Apple Developer account is needed).

The hard constraint: **no Mac, at any point.** All compilation happens on GitHub Actions
`macos-15` runners. This is viable — macOS runners ship Xcode, and macOS minutes are free on
public repos — but it removes Xcode, the Simulator, SwiftUI previews, and the debugger from the
loop. Most of the tooling decisions below exist specifically to compensate for that, and they are
the difference between this being workable and being miserable. Target repo:
a new public `Ishi-Reader-IOS` (GPLv3, inherited via Readium).

## Non-negotiable sequencing

**Phase 0 ships an installable hello-world IPA before any port code is written.** With no local
toolchain, the pipeline is the riskiest part of the project and the cheapest to validate. Do not
write app code until a build artifact from CI has actually launched on the target iPhone via
SideStore.

**Compile every phase; defer on-device installs.** These are separate decisions and only the second
is optional. CI compiles for free on every push with no Mac involved, so there is never a reason to
accumulate uncompiled Swift -- 24.5k lines compiled for the first time at the end does not yield a
nearly-working app, it yields an error cascade in which one wrong model type produces hundreds of
misleading errors across files written weeks earlier, plus `unable to type-check this expression in
reasonable time` in any slightly-wrong view. Compiling every ~200 lines keeps every error inside
code that is still fresh. Installing on-device, by contrast, costs an App ID against the
10-per-rolling-week free-account quota, so batch installs at milestones (end of Phases 0, 2, 3, 5,
6, 9) rather than at every phase.


---

## Phase 0 outcome (complete bar the SideStore install)

All three workflows are green on `f6b6634`. `check` runs in ~6 min, `release` produces a
verified arm64 IPA, `snapshot` produces real screenshots. The remaining gate item is installing
the IPA via SideStore, which needs a physical device.

Four things the pipeline taught us that were not obvious when this plan was written:

1. **The runner has Xcode 26.3, not the Xcode 16 assumed here.** `xcode-version` is now pinned to
   `'26'` rather than `latest-stable`, so a major toolchain bump cannot land unannounced -- a
   failure mode with no local Mac to diagnose it.
2. **Creating an asset catalog silently obliges you to supply an AppIcon**, and the build fails
   without one.
3. **Two separate silent failures shipped green.** The screenshot harness wrote blank white PNGs
   (`UIWindow.drawHierarchy` does not render on a scene-less window; now uses `ImageRenderer`),
   and a malformed `AppIcon/Contents.json` -- `"scale"` present, required `"size": "1024x1024"`
   missing -- made actool emit no icon, no warning, and a blank app. Neither failed CI. The
   standing lesson for this project: **with no Mac, "CI went green" is not evidence it worked.**
   Every output now carries an assertion -- the harness fails on a flat render, and `check`
   verifies packaging invariants against the built bundle.
4. **Build-output assertions belong in CI, not unit tests.** An attempt to assert the icon from
   XCTest failed because `CFBundleIconName` is written in Release but not Debug. The invariants
   that hold across configurations are the loose `AppIcon*.png` files and `Assets.car` size.

Still outstanding: the app icon is a static frame from an animated GIF and is a detailed
illustration -- worth reviewing at home-screen size. `check` at ~6 min is close enough to the
5-minute target that the planned CI optimisation pass (dropping Homebrew, caching DerivedData,
splitting the job) is deferred until it actually hurts.

---

## Phase 1 outcome (models, network, database)

Green on `9191187`: 165 tests, 0 failures. Four commits — the wire models, the network layer, the
GRDB schema, and a fix — each landed separately so a failure would name its own cause. With CI as
the only compiler, a single large commit turns one mistake into a guessing game; as it was, the
first run reported exactly three errors and all three were one cause.

Seven things worth recording, four of them behavioural bugs that Swift's or a library's defaults
would have introduced on their own:

1. **kotlinx falls back to a constructor default for an absent key; Swift's synthesised `Codable`
   throws.** `/api/auth/users` strips `isAdmin`, `needsPasswordSetup` and `anilistConnected`
   before anyone is signed in, so the login picker's *first* request would have failed
   `keyNotFound`. Every model with a defaulted field hand-writes `init(from:)` over two helpers in
   `CodableSupport.swift`; `encode(to:)` stays synthesised so the shared `CodingKeys` enum keeps
   the two directions from drifting.
2. **`ListeningTimeRequest` must send `startedAt: null` explicitly.** The route validates it as
   `(startedAt !== null && typeof startedAt !== "number")`, and an absent key is `undefined`,
   which fails both halves and 400s. Swift's synthesised encoder uses `encodeIfPresent` for
   optionals and would have omitted it — rejecting every "stopped listening" flush, i.e. exactly
   the case where it is nil.
3. **Query values are percent-encoded down to the RFC 3986 unreserved set**, not left to
   `URLComponents`, which leaves `+` and `=` alone. Every userdata route is keyed by `manifestUrl`
   and those URLs embed a base64-encoded filesystem path; a `+` reaching Next.js unencoded is
   decoded as a space by `URLSearchParams`, so that book would hash to a different identity and
   silently lose its position, highlights and reading time.
4. **No Keychain.** The only secret is the httpOnly `ishi_session` cookie, the server sets a
   30-day `Max-Age`, and `HTTPCookieStorage` already persists it to the app container with the
   same protection class everything else here gets. Android needed a hand-written
   `PersistentCookieJar` only because OkHttp ships no cookie store at all. A test asserts the
   cookie parses as persistent rather than session-only, since that one property is the
   difference between staying signed in and being signed out on every cold start.
5. **The migrator is not `eraseDatabaseOnSchemaChange`.** Android's
   `fallbackToDestructiveMigration()` is defensible there; here the outbox tables hold writes the
   server has never seen, so a silent wipe on a schema change would discard a highlight or a
   reading session the user actually made, without saying anything.
6. **A real divergence found in Android, left unfixed there but not repeated here.** The website
   writes a numeric pixel width into library-prefs' `coverSize`; both mobile clients write
   `"small"`/`"medium"`/`"large"`. Android decodes the whole prefs blob through one struct inside
   a `runCatching`, so for any account that has touched the website's cover-size slider, Android
   silently falls back to *every* default — losing the user's theme and accent colour too. The iOS
   repository reads each key independently.

7. **A stored reading position came back as `false`.** GRDB's automatic JSON encoding only
   applies to a `Decodable` property that asks its decoder for a *keyed or unkeyed* container — a
   struct or an array. `JSONValue` asks for a single-value container, because a JSON value can be
   a bare string or number as easily as an object, so GRDB handed it the raw column text and the
   first thing `JSONValue.init(from:)` tries is `Bool`. Every book would have reset to page one on
   launch. `JSONValue` is now `DatabaseValueConvertible` outright, storing JSON text explicitly
   rather than by accident; `[JSONValue]` and `[String: JSONValue]` were fine throughout, because
   the container is what decides.

   **How it was caught is the point.** The write succeeded, the read succeeded, and the value was
   wrong — a third instance of this project's recurring failure shape. It surfaced only because
   the round-trip test compared the *whole* locator rather than asserting it was non-nil. A
   non-nil check would have passed. Assert the value, not its presence.

`FixtureInventoryTests` exists because of Phase 0's lesson: it compares the fixture directory
against a written-down inventory, so a new capture cannot sit untested and a broken `#filePath`
cannot quietly turn the whole decode suite into a no-op.

GRDB is pinned to an exact version (`7.12.1`) rather than a range, for the same reason Xcode is:
with no Mac, a dependency that quietly resolves differently between a green run and a release
build is a defect nobody can reproduce. Adding it pushed `check` from ~6 to ~10 minutes on a cold
SPM cache; the cache key is `hashFiles('project.yml')`, so that cost recurs only when the
dependency list actually changes.

---

## Phase 2 outcome (shell, library, home, series, detail, shelves, settings)

Six slices, each committed and verified on its own: the data layer the screens need, the login
flow and theme, the library grid, reading position plus Home's shelves, the series grid and book
detail, and shelves plus settings plus the tab shell. The same reasoning as Phase 1 — with CI as
the only compiler, one commit per slice means a failure names its own cause.

What the app does now: signs in, lists the library with search and sort, derives Home's four
shelves exactly as the website does, groups the library into series, shows a book's own page with
its position-derived progress, lets the user author custom shelves with the website's emoji
picker, and carries theme, accent, cover size and shelf order through the server's shared prefs
blob. The reader itself is Phase 3, so the detail screen's primary action is deliberately
disabled and says so.

### Things worth recording

**1. `??`'s right-hand side is a non-async autoclosure.**
`user = current?.user ?? (try? await auth.cachedUser())` does not compile, for exactly the reason
`XCTAssert`'s arguments did not in Phase 1. Two different constructs, one rule: an autoclosure
parameter is not an async context. Written out as an `if`/`else` at the site, with the reason
beside it.

**2. xcbeautify drops the file and line from a compiler diagnostic, and a build failure produces
no `.xcresult`.** The error above reached me as the bare words "'async' call in a function that
does not support concurrency" — no position, nothing to grep. That cost a full round trip to
locate by reading. `check.yml` now tees both `xcodebuild` invocations to `build/logs/` and uploads
them on failure. On the very next failure that artifact gave file, line, column and the offending
source line. This is the single highest-value change of the phase: the inner loop's latency is the
project's bottleneck, and a failure that does not say where it is doubles it.

**3. A `"#` inside a `#"…"#` raw string closes the delimiter early — third occurrence.** Every
JSON fixture carrying a hex colour needs `##"…"##`. It is now a known-and-checked pattern rather
than a surprise: `grep -rn '#"' Tests/ | grep '"#[0-9A-Fa-f]'` finds them all.

**4. GRDB's `write`/`read` have sync and async overloads, and an `async` function selects the
async one.** The same `try database.writer.write { … }` compiles in a non-async test and fails in
an `async` one, which reads as the call being wrong when it is the context that changed.

**5. `ImageRenderer` does not run `onAppear` either — not just `.task`.** Android's `FlowRow` has
no SwiftUI equivalent on iOS 17, and the obvious port is a `GeometryReader` that measures its
children into `@State` and lays out on the next pass. Under the screenshot harness that renders as
one unwrapped overflowing row in every image, because the measuring pass never runs. Implemented
as a `Layout` conformance instead, which computes synchronously during layout. The general lesson:
a view whose correctness depends on a second pass cannot be reviewed by this project at all.

**6. Reading position's conflict rule arrived earlier than planned, because Home needs it.**
`PositionRepository` is local-first and its rule is *a pending local write always wins, with no
comparison* — the answer the Android build reached after two wrong ones. Both wrong answers are
now pinned by tests rather than described in a comment: adopting whichever side is further along
undoes deliberate backwards reading, and comparing save timestamps silently drops local writes on
any device whose clock runs behind the server's. Phase 5 inherits the outbox drain; the rule
itself is settled.

**7. Two concurrency primitives Swift does not supply.** `withTimeLimit` ports Kotlin's
`withTimeoutOrNull`, needed because `APIClient`'s 30-seconds-per-request budget is right for a
user-initiated call and wrong for the position check Home runs once per previously-read book.
`mapConcurrently` bounds the fan-out: Android's unbounded `awaitAll` would, on iOS, queue most
requests behind `URLSession`'s per-host connection limit and then run the per-request timeout down
on calls that had not been sent yet — turning a slow refresh into a wrong one.

**8. Cancelling an in-flight request is not the same as superseding it.** The accent picker fires
on every drag movement. Cancelling the previous patch still leaves a request already on the wire
free to complete, and it can be the last to arrive — leaving the server holding a colour the user
only dragged through, invisible until the next launch. Settings patches are serialised instead,
each sending the *latest* value rather than the one that triggered it.

**9. A shelf entry outlives the book it points at.** The prefs blob keeps a url; the library can
lose the book. Every join is `compactMap`, and the count on an overview row is the joined count,
not the stored one — otherwise a row claims five books and shows three.

**10. The emoji picker is transcribed and verified, not reimplemented.** All 557 choices come from
the website's own `shelfIcons.ts`, checked identical icon-for-icon and label-for-label by script
before committing. These strings are what gets stored, so a shelf created on one client has to
show the same icon on the other.

**11. Learning a position is not reading a book.** `/api/userdata/position` answers with the
locator and no time of its own, so adopting the server's position has nothing truthful to stamp
`updatedAtMillis` with. Writing "now" is the same reshuffling bug the no-change guard was added
for, one step earlier: on a first sighting there is no local row to compare against, so a fresh
install would mark every previously-read book as read today and Continue Reading would come out in
whatever order the per-book checks finished in. An adopted row keeps this device's own read time,
or 0 when it has none, and Home falls back to the server's `lastReadAt`. The symptom that found it
was a dismissal being stored at the wall clock rather than at the time the book was read.

**12. `check` was not compiling the screenshot target, and `snapshot` is off the push trigger.**
So a screenshot file that did not compile stayed green on every push and only surfaced when
someone went looking for screenshots -- which is exactly when the artifact is wanted and a round
trip costs the most. `check` now runs `build-for-testing` on the snapshot scheme, sharing the
default DerivedData with the test run so it is that bundle's own compile and little else. The
error it would have caught: a *default argument* is evaluated in a nonisolated context however
`@MainActor` the function holding it is, so `user: PublicUser? = LoginViewModel.previewUsers.first`
does not compile. The preview fixtures are now `nonisolated` -- they are immutable value data with
no reason to be actor-bound.

**13. The only Release-configuration step in the repo asserted a key the toolchain does not
write.** `release` checked `CFBundleIconName` on the premise that Xcode writes it in Release and
not in Debug. It writes it in neither: this project supplies an *explicit* Info.plist, and the key
is only injected into a generated one. Three green IPAs had shipped without it, rendering their
icon from the loose `AppIcon*.png` actool emplaces. `project.yml` now declares
`CFBundleIconName: AppIcon` itself, which is what iOS 17 uses to find the icon inside `Assets.car`
-- and because that makes the key present whether or not the catalog compiled to anything, the
assertion that actually proves an icon exists (the emplaced PNGs and the catalog's size) moved
into `Tools/verify-bundle.sh`, which `check` and `release` now both run over their own bundle. An
invariant only one of them enforces is an invariant that stops holding in the artifact people
install.

**14. The screenshots were pictures of nothing, and CI called them green.** This is the worst
defect of the phase, because the artifact it produced is the project's only substitute for
looking at a screen. `ImageRenderer` renders SwiftUI's own drawing with no UIKit host, so every
view SwiftUI builds out of a UIKit controller -- `NavigationStack`, `List`, `TabView`, the
searchable bar -- was replaced by UIKit's unsupported-content placeholder: a `systemYellow` field
behind a red no-entry sign. 176 of the 228 images in the Phase 2 run were byte-identical copies
of it, differing only by device size, and the eight Login images were a flat background. The
blankness guard that was supposed to catch exactly this counted about fifty distinct colours in
the placeholder (antialiasing on a red curve) and passed it.

The harness now hosts the view in a real `UIWindow` and draws that, with `drawHierarchy` first
and `layer.render` as the fallback when the window is larger than the simulator's display, and it
fails on a frame that is mostly placeholder yellow as well as on a flat one. Two lessons worth
keeping separately: a verifier that only knows one way of being wrong will certify the next one,
and *a tool's failure mode is part of its contract* -- `ImageRenderer` not rendering UIKit-backed
content is documented behaviour, and finding 5 above (it runs neither `.task` nor `onAppear`) was
half of the same fact arriving earlier without being followed up.

**15. What the first real screenshots showed.** Two defects, both invisible to every test and
both found by looking. The series fan's column width came from the website's own 200/110 ratio,
which is sized for a mouse-width grid: at phone widths a rotated side cover reaches further than
half a column, so neighbouring fans overlapped and two series read as one pile of six covers. The
column is now derived from how far a cover rotated 20 degrees actually reaches. And the detail
screen's chip row showed three date formats at once -- `Added: Nov 30, 2024` beside
`Modified: 2024-11-30` -- because the manifest dates were printed raw while the website renders
both through one calibre-style formatter, in UTC, passing a bare year through untouched. Ported
exactly, so the same book does not read differently depending on which client opened it.

The series title also moved out from over the artwork to beneath the stack: the website slides it
up on hover, which is no behaviour at all on a touch screen, so it has to be permanent -- and a
permanent panel clipped to one cover's width is both uglier and likelier to truncate than the
space below.

### Platform divergences accepted this phase

| Android | iOS | Why |
|---|---|---|
| Navigation drawer (settings) | Sheet | There is no drawer idiom on iOS; the platform's own apps put this behind a button. |
| Swipeable pager for the four tabs | `TabView`, no swipe between tabs | A horizontal swipe means something else inside the reader and the comic viewer; a shell that swiped would fight them. Per-tab navigation stacks come free. |
| Library search is case-insensitive substring | Also folds diacritics | A search is a local read-only view, so a broader match can only surface a book the reader wanted. Nothing is written, so no client can disagree about a stored value. |
| Hand-rolled long-press drag to reorder shelves | `List` `onMove`, plus per-row Move Up/Down | `onMove` reports once per completed gesture, so the reorder can persist immediately; the menu rows are the only route when a drag is unavailable, VoiceOver included. |
| `java.net.URLDecoder` turns `+` into a space | Left alone | Already recorded in Phase 1; stated again because `manifestURL` is now on the hot path for every screen. |

### Deliberately deferred, and where to

Book detail's annotations list, reading-timer snapshot, completed-read history and AniList
tracking each read from a repository that does not exist yet (Phases 4 and 8). The settings sheet
has no "only show downloaded books" toggle or downloaded-files section (Phase 5) and offers a
fixed set of accent swatches rather than the colour wheel (Phase 8) — the swatches write the same
`accentColor` string the wheel will. Each omission is noted at its own call site, not only here.

---

## Phase 3 outcome (EPUB reader)

The largest phase, taken in slices small enough that a CI failure names its own cause.

| Slice | What it covers | State |
|---|---|---|
| 3a | Pin Readium, and prove it parses an EPUB | done (`2c40335`) |
| 3b | Download a book and open it as a `Publication` | done (`c76ed59`) |
| 3c | `EPUBNavigatorViewController` on screen, Read button wired, chrome tap/fade, safe area | done |
| 3d | Position save/restore, with cross-platform locator resolution | done | |
| 3e | TOC panel with chapter titles, and the return-to-position bar | done | |
| 3f | Reader settings sheet mapped onto `EPUBPreferences` | done | |
| 3g-1 | The dynamic page count itself, driven by the navigator's viewport | done | |
| 3g-2 | The page-count cache and its layout fingerprint | done | |
| 3g-3 | The sweeper: orchestration (a), hidden navigators (b) | done | |
| 3g-4a | What the footer says: the position model and its arithmetic | done (`70fa7e0`) |
| 3g-4b | The two page overlays, and the Display settings rows | done (`306d29c`) |
| 3g-4c | Wiring the sweep and the footer to the reader, and "Recalculate Page Numbers" | done (`b5c5dc1`) |
| 3h | The chapter scrub bar, the last piece of Android's reader chrome | done (`c654623`) |

**The reader opens a local file, never the server's manifest.** Settled by reading both sides:
the bundled Go Readium server only serves an exploded web publication and has no endpoint for the
original bytes at all, which is why Ishi-Read's Next.js app grew `/api/books/download` — a route
that exists *for the Android client* and says so in its own comment. Android started on the
remote-manifest path and moved off it; iOS starts where Android ended up.

**The return-to-position bar belongs to 3e, not 3d.** The phase table had it beside position
save/restore, which reads as a "resume where you left off" affordance. Android's own comment
settles otherwise: it mirrors the website's `returnLocator`, is set *right before jumping to an
annotation from the panel*, and is cleared once used. It is an undo for a jump, so it needs
something that jumps first -- the TOC in 3e, and the annotations panel in Phase 4.

### Things worth recording

**16. 3.11.1 does not need an HTTP server for EPUB, and `ReadiumAdapterGCDWebServer` is
deprecated outright.** It was added in 3a with a comment asserting the navigator needs one. The
toolkit's own changelog for this line says the PDF navigator was the last component that did, and
to remove the dependency; `EPUBNavigatorViewController`'s `httpServer:` initialiser is deprecated
and documented as *ignored*. Resources reach the web view through a custom URL scheme handler
instead. Only `CBZNavigatorViewController` still wants a server, and Phase 7 will not use it —
Android renders comics as a fixed-layout publication through the EPUB navigator, which is the
same route here. Verified against the 3.11.1 tag's own sources, not from memory. Removed in
`project.yml`, with the corrected reasoning kept where the dependency used to be declared.

**17. A `Content-Length` mismatch is only evidence of truncation in one direction.** A short
download is refused, because a truncated file renamed into place becomes a permanently broken book:
every later open reads the cache and never re-fetches. But that header counts bytes *on the wire*,
and a self-hosted instance behind a gzipping reverse proxy legitimately leaves a larger file on
disk once URLSession decompresses it. Refusing on inequality would have made every book on such a
server unopenable — a far worse failure than the one being guarded against.

**18. No `.part` file, unlike Android.** Android streams bytes into the destination itself, so it
has to write `<key>.part` and rename on completion, and every directory listing has to filter
those out. `URLSession.download` already writes to its own temporary location, so the move into
place *is* the commit and a partial copy can never appear in the books directory. The guard was
ported as a comment explaining why it is absent rather than as code.

**19. Downloads live in Application Support, not Caches.** iOS reclaims Caches under disk
pressure whenever it likes, including while a book is open, and a publication whose file vanishes
mid-read is a crash with no explanation. Excluded from backup instead, since every byte of it is
re-downloadable. Android's equivalent uses `filesDir` for the same reason.

**20. The toolkit's input observers, never a SwiftUI gesture.** Its SwiftUI guide is explicit:
a touch modifier over the navigator stops the reader interacting with the book at all. Taps go
through `navigator.addObserver(.tap { … })` instead. Order is load-bearing — observers run in the
order they were added and one that handles an event re-delivers it to the rest with a `cancel`
phase, which `ActivatePointerObserver` treats as a failed recognition. So
`DirectionalNavigationAdapter` is bound *first* and the chrome toggle second: an edge tap turns the
page and does not also toggle the chrome, with no geometry duplicated between the two.

**21. The reader opens with its chrome visible, unlike Android.** `ReaderActivity` calls
`setChromeVisible(false)` and leans on the hardware back button being there regardless. iOS has
neither that nor an edge-swipe back, since the navigator's web view consumes horizontal gestures —
so opening with the bar hidden would leave the only way out a tap the user has no reason to expect.
First tap hides it, as on Android.

**22. Readium's default content insets are the reason the page does not jump.** They are 34pt
compact / 62pt regular, include the safe area, and are documented as deliberately large enough to
absorb the status bar appearing and disappearing. The navigator therefore gets
`.ignoresSafeArea()` and no SwiftUI inset of its own — insetting it twice is how a reader ends up
reflowing its text on every tap.

**23. The reader's own page cannot be screenshotted by this project.** It is a web view, and the
harness gives a view 50ms on a run loop with no network; a captured page would be an empty frame,
which is precisely the plausible-looking rubbish finding 14 was about. `ReaderScreenshots` covers
the states that are real SwiftUI — opening, a long title truncating beside the close button,
both failure messages, and the chrome hidden — and the typeset page is a device check, listed as
one in Verification.

**24. `.frame(width:)` plus `.aspectRatio(_:contentMode: .fit)` is not a fixed box, and the book
detail header had been wrong since Phase 2.** The aspect-ratio modifier sits *outside* the fixed
frame, so all it can do is reshape the proposal the frame then ignores for width and has no
opinion about for height. The cover therefore stretched to whatever height the text column beside
it happened to be: 120x259 for a book with only a title, and an audiobook's supposedly square art
came out portrait. `BookCoverCard` gets away with the identical pair only because its frame is
`maxWidth: .infinity` and can accept the reshaped proposal, and the series fan only because its
container's height is fixed. Fixed by giving both dimensions. Found by looking at the Phase 3
screenshots, not by any test -- the third time this phase's "look at it" step has paid for itself,
and the second time (after the fan) that derived geometry beat a ratio.

**25. A saved locator's href is not a key other clients can be trusted to agree on.** The
website's own reader says so at length, and iOS is in exactly Android's position: this app opens a
book from its own downloaded file, parsed by the Swift toolkit's archive reader, while the website
reads the manifest the Go Readium server generates from those same bytes. Two independent parsers
of one file can name the same resource differently while both agreeing on its numeric
`locations.position`, which they derive from reading order alone. So a stored position is resolved
before it ever reaches the navigator -- `publication.locate` first (href as-is, else closest by
`totalProgression`), then this app's own lookup by position number, then nil and start at the
beginning. The failure being avoided is known rather than hypothetical: on the website an unknown
href threw three layers down and left the reader stuck on the cover with no error.

**26. Two `JSONValue` types, and the bridge between them is serialized JSON.** Readium 3.11
replaced `Any` with its own type-safe `JSONValue` throughout, and this app has had one since Phase
1. Inside the app module the bare name resolves to the app's, so Readium's gets spelled out. They
are converted through `Data` rather than mapped case by case: JSON is the format the position
actually travels in -- the server stores whatever the first client wrote and hands it back
unexamined -- so a round trip through it is the thing worth being faithful to, where a hand-written
mapping would be a second implementation of the same format, free to disagree with the first. The
read side tries the modern parse and then `legacyJSONString`, which is the only path that accepts
the absolute hrefs older writers produced.

**27. `getOrNil()` is not public API.** It reads like one -- the toolkit uses it on every
`ReadResult` in its own sources -- but it lives in `ReadiumInternal`. `try? await ….get()` is the
public equivalent.

**28. Closing the reader waits for the position writes.** Saves are serialised through a chained
task so two page turns cannot race to be the last writer, and the close button awaits that chain
before dismissing. Without the barrier, shutting the reader on the page just turned can outrun the
save of that page, and the book reopens one page back -- the single most noticeable way a reader
can feel broken.

**29. The chapter-title index is prebuilt because the obvious version is unusable.** Android
measured the per-call implementation on a 555-resource book with a 551-entry TOC: ~150,000 URL
comparisons, over a million allocations, and 1.7s frames on the UI thread -- on every page turn.
Resolving the whole reading-order-index to title mapping once at open makes each lookup a hash
and an array read. The per-resource scan is *replayed* rather than collapsed into one sweep,
because the running best may only move forward: a TOC listed out of reading order genuinely
resolves differently depending on which resource is asked about, and that is pinned by a test.

**30. Android keys that index on the URL value and explains why the string would be wrong; in
Swift the opposite holds.** `AnyURL ==` is deprecated here *precisely because* it is
`lhs.string == rhs.string` and nothing more, so keying on the value buys no extra precision and
warns at every lookup. The toolkit's own `firstIndexWithHREF` compares normalised strings. A
ported comment is not a ported fact.

**31. `navigator.currentLocation` is nil until the view loads, when it was given no initial
location.** Found by a failing test rather than on a device, which is the whole point of having
one: a jump out of the contents panel on a book opened for the first time recorded nothing to
return to, so the undo bar would silently not appear in exactly the case a reader is likeliest to
jump. The model now tracks the locator itself, seeded from the resolved saved position and kept
current by `locationDidChange`.

**33. Setting Readium's `theme` as well as the colours, where the other two clients set only the
colours.** Android's model says the website drives every theme purely through
`backgroundColor`/`textColor` overrides and never touches Readium's own `Theme`, and that it does
so because those overrides are the only per-theme mechanism `EpubPreferences` exposes. Reading
readium-css itself shows what that misses. The rule a user colour emits is

```css
:root[style*="--USER__textColor"] *:not(h1):not(h2):not(h3):not(h4):not(h5):not(h6):not(pre) {
  color: inherit !important;
}
```

-- headings and `<pre>` keep whatever colour the publisher gave them, so a book styling `h2` in
mid-grey has near-invisible headings on a black page, and `a` is *not* excluded, so links lose
their colour entirely. Night mode's rule is `*:not(a) { color: inherit !important }` plus explicit
link colours, which fixes both, and the user's own hexes still win because they land on `--USER__*`
while the appearance presets only set the `--RS__*` fallbacks. So this port picks `.light`/`.dark`
from the background's luminance. `.sepia` is never used: it adds `mix-blend-mode: multiply` to
every image, which changes how a book looks rather than fixing anything.

**34. Column count comes back, because Swift's toolkit has it and Kotlin's did not.** Android
documents leaving it out: its `ColumnCount` enum has only `AUTO`. Swift's has `auto`, `one` and
`two`, and the website has had a three-way `columnCount` setting all along. So this is web
behaviour reaching a second client, not an invention. Readium gates it on `!scroll`, so the row is
disabled in scrolled layout rather than quietly ignored.

**35. Vertical margin is the one setting that cannot be submitted to a live navigator, and the
reason is worth knowing before Phase 7.** It is not a Readium preference; it reaches the page as
the navigator's content inset, which the *spread views* read in their own `applySettings()`. That
runs when a spread loads and when VoiceOver is toggled -- `EPUBNavigatorViewController.submitPreferences`
does not reach it (its own `applySettings()` only repaints the background and toggles pagination
scrolling), and nothing public invalidates pagination on demand. A submitted margin would sit
there doing nothing until the reader turned into a new resource. So that one setting rebuilds the
navigator, from the publication already in hand -- a re-render, not a re-download -- and lands on
the same page. Everything else goes through `submitPreferences` and updates under the open sheet.

**36. Readium's own preference ranges are declared, and Android inferred one of them wrong.**
`EPUBPreferencesEditor` states every bound and step outright: `fontSize` 0.1-5.0 by 0.1,
`pageMargins` 0.0-4.0 by 0.3, `lineHeight` 1.0-2.0, `paragraphSpacing` 0.0-2.0,
`paragraphIndent` 0.0-3.0, `wordSpacing` and `letterSpacing` 0.0-1.0. Android's comment says the
`pageMargins` bounds "could not be confirmed" and settles on 0.5-4.0 by inference; its
paragraph-spacing slider runs to 3.0, outside the declared range. Nothing clamps a submitted
value -- the range lives in the editor, not the resolver -- so Android's headroom is not broken,
merely beyond what Readium's own UI would offer. This side uses the declared ranges.

**37. OpenDyslexic is free; AccessibleDfA is a trap.** `EPUBNavigatorViewModel.init` appends a
`CSSFontFamilyDeclaration` for OpenDyslexic's four faces out of the navigator's own bundle, so
naming `FontFamily.openDyslexic` is enough. `FontFamily.accessibleDfA` and `.iaWriterDuospace`
exist as constants and their files ship in `readium-css/fonts`, but nothing declares them --
no `@font-face` anywhere in the navigator's assets -- so offering either would silently fall back
to the publisher's font.

**38. The screenshots had never been drawn with a notch.** Found while reviewing 3e: the reader's
chrome sat flush against the top of the frame, which would put it under the clock on a real phone.
It turned out not to be a layout bug but a harness one -- the window is sized to a device the
simulator is not running, so whatever safe area it inherited described the host. Every screenshot
this project has produced was missing the top ~59pt of inset on a phone. The harness now declares
per-device insets and applies only the shortfall, so a host window that does report insets is not
counted twice. This is the fourth defect the look-at-the-screenshots step has caught, and the
first one in the instrument rather than in the app.

**40. The Swift toolkit has no `PaginationListener`, and does not need one.** Android's whole
dynamic page count hangs off `EpubNavigatorFragment.PaginationListener.onPageChanged(pageIndex,
totalPages, locator)`, which has no Swift counterpart -- the obvious reading is that this part of
the port is blocked on reaching into internals. It is not. The toolkit's injected script computes

```js
b = { first: scrollX / scrollWidth, last: (scrollX + innerWidth) / scrollWidth }
```

and publishes that range as `NavigatorViewport.Resource.progression`, which arrives through
`ViewportObservingNavigatorDelegate` -- a protocol `EPUBNavigatorDelegate` already refines, so
there is nothing extra to wire. The width of that range is `innerWidth / scrollWidth`, the
reciprocal of the page count, and the offset divided by the width is the page index. Those are
the same two numbers Kotlin's listener carries, taken one division earlier. The arithmetic is
pinned by a test that walks every page of every resource length from 1 to 40.

**41. The resource on screen measures itself for free.** Because the viewport reports the current
resource's page count as a side effect of reporting where in it the reader is, the chapter being
read never has to be swept. That is the one resource a sweep would otherwise contend with the
foreground navigator to measure.

**43. The sweeper measures by rendering, and on iOS that needs no JavaScript.** Android's
`PageCountSweeper` polls the live web view over `evaluateJavascript`, reading the page count out
of the DOM and watching image and font load state to decide when a resource has stopped
reflowing. It has to: `PaginationListener` fires once and cannot say whether the layout settled.
Here the viewport reports the visible progression range on *every* relayout, so settling is
watching the number stop changing -- no script, no DOM access, and no load-state heuristics to go
stale against a toolkit upgrade. Three consecutive identical readings rather than two, because
Readium debounces its progression notification by 300ms and then recomputes the location behind a
100ms poll, so a single repeat can be two reads of one notification rather than evidence of
anything.

**44. The sweep's measurer is a protocol, and that is what makes the slice testable.** Rendering
needs a window, a web view and a settled run loop, none of which this project can produce. With
the measurement behind `ResourceMeasuring`, everything that has logic -- resuming from a
checkpoint, slicing, progress, the fallback for a resource that will not settle -- is covered by
twenty tests that need no simulator, and the untestable part is a thin adapter.

**45. The final checkpoint is awaited inline, not detached.** The first attempt used
`Task.detached`, on the belief that an `await` inside a cancelled task would not run. That is
backwards: Swift's cancellation is cooperative, so awaiting a non-throwing async call in a
cancelled task executes normally. Inline is both correct and better -- a caller that awaits the
sweep knows the write landed, which a detached task cannot promise.

**46. Byte progress is deferred to Phase 5, deliberately.** The async `download(for:)` hands back
a finished file and nothing else; progress means a task delegate whose interaction with that
convenience cannot be verified from Windows. The reader shows an indeterminate "Downloading…"
state until Phase 5, which owns the per-book rings that actually need the number and can check it
alongside them.

---

**47. A percent shown next to a page number has to be derived from that page number.** Not from
the locator's `totalProgression`, which is what every other percentage in the app uses. The two
measures genuinely disagree: `totalProgression` is chunk-density based and real pages are not, and
the ratio between them varies chapter to chapter. So "206 of 272 (42.0%)" is two numbers each
correct for what it measures, which reads as a bug anyway. Android resolved this the same way and
says so; the port keeps the split exactly — `percent` alone stays on `totalProgression` so it
agrees with the library screen when no page count exists at all, while `pagePercent` derives its
percent from the pages beside it. `custom` mode goes further and *always* derives from the pages,
even with the page cells switched off, so that toggling a cell never moves the percentage.

**48. None of the footer's settings belong in the layout fingerprint.** They decide how a page
number is displayed; none of them moves a word on the page. The fingerprint keys the page-count
cache, so including one would throw away a finished sweep of a 500-resource book because the
reader nudged the footer from centre to right — the most expensive possible response to a cosmetic
choice. Recorded as a note on `layoutFingerprint` itself, next to the existing one explaining why
`theme` is absent for the same reason.

**49. `PositionDisplayMode.none` would have been a landmine, so it is `off`.** A Swift enum case
named `none` shadows `Optional.none`: the day anything holds a `PositionDisplayMode?`, the `.none`
spelling silently resolves to the empty optional rather than to the case, and the compiler is
happy either way. Android's `NONE` has no such problem. The reader-facing label was always "Off",
so the rename costs nothing — and Phase 7 will need an optional of this type when it ports
`forComicRendering`.

**50. Android's `PositionDisplayMode` doc comment contradicts its own code, and the code wins.**
The comment describes `PAGE_PERCENT` as showing "a whole-number percent in parentheses, distinct
from `PERCENT`'s own one-decimal format used everywhere else in the app". Its implementation calls
the shared `formatPercent` for both, which is one decimal. The port follows the code: one decimal
everywhere, which is also what `roundPercent` already guarantees on this side. Noted only because
it decides what iOS renders.

**51. The staging takes preferences per sweep, not per book, and that is a bug fix rather than a
style choice.** The first version captured the preferences when the staging was built, alongside
the navigator. Since the model dismantles the measurers after every sweep, the *second* sweep of a
session would have rebuilt its navigators from the stored preferences -- the ones the book was
opened with -- and measured the font size the reader had just changed away from. The result is the
worst shape a bug can take here: a plausible page count for a layout nobody is looking at, written
into the cache as though it were right, with nothing afterwards able to tell it was wrong. Passing
them to `makeMeasurers` makes it impossible to forget, and `EPUBPreferences` is `Hashable`, so the
staging can also notice a mismatch and rebuild.

**52. Publishing the page count needs a "not available" state, because the tracker keeps its last
answer.** `publishPageCount()` runs on every viewport report, and the tracker holds whatever it was
last told. So clearing the count when the reader switches to scrolled layout -- or when a device
cannot build a single measurer -- was undone by the very next page turn, which republished the
stale paginated count. A flag, rather than clearing the fingerprint, is also what stops a device
that cannot measure from retrying on every page turn for the rest of the session.

**53. A cancelled sweep must never be written to the completed row.** Leaving a book cancels the
sweep, and the sweeper returns what it managed to measure -- a partial answer. Writing that where a
finished one goes would leave the book with a page count permanently short by whatever was left,
and nothing to correct it, since the cache read that follows would find it and never sweep again.
The sweeper's own final flush has already stored the same counts as a *partial*, so the cancelled
path costs the completed row and nothing else, and the next open resumes. One `Task.isCancelled`
check carries all of that.

**54. The measurer count is scaled by memory, not cores, and iOS gives no `isLowRamDevice`.**
Android reads `ActivityManager.memoryClass` and bails to one worker on a low-RAM device. Neither
exists here, so the port reads `ProcessInfo.physicalMemory` directly and keeps Android's other
bound, half the core count. The reasoning is the same and matters more on this platform: every
measurer is a `WKWebView` holding a rendered resource, and iOS answers memory pressure by killing
the app rather than by slowing it down -- which for a reader means losing their place. Hence also
the two things Android has no need of: the sweep is dismantled when the app leaves the foreground,
and again on a memory warning.

**55. The harness pinned every screen to the full device size, which is the same thing as telling
it to ignore the safe area.** Every root was wrapped in `.frame(width:height:)`, so content filled
the window edge to edge and `additionalSafeAreaInsets` reached it only as an environment value. A
`NavigationStack` reads that and insets its own bar, which is why every sheet looked right and
nothing seemed wrong for five slices; an ordinary `VStack` does not, so the reader's chrome was
drawn under the Dynamic Island in every capture since the insets were added in 3e, and the
position footer under the home indicator in every capture that had one. The hosting controller now
sizes the root to its own safe area, as a device does.

**I diagnosed this wrongly the first time, and the wrong fix is still in the tree.** Seeing the
chrome flush to the frame, I blamed `ReaderContent`: a `ZStack` whose siblings called
`ignoresSafeArea()`, which I reasoned must be consuming the safe area for the whole stack. I
restructured it so the page is a `background` behind the chrome and committed that as a fix
(`1c071ab`). It changed the render by not one pixel, because there was nothing wrong with it.
Four probe screens -- a plain `VStack`, the background form, the sibling form, and the explicit
form -- then put the question beyond argument: the first three land on exactly 59pt and 818pt and
are identical to the point. `ignoresSafeArea` never leaked out of either structure. The
restructure stays, because a background genuinely cannot alter the layout of what it is behind
where a sibling could, but it is a tidy-up and not a fix, and the commit that called it one was
wrong.

**The plausible-looking wrong fix is `safeAreaPadding()`.** The fourth probe used it and landed
16pt *inside* the safe area at both ends, because it adds the default padding on top of an inset
that was already correct. Anyone meeting this again and reaching for the explicit form gets a
layout that looks almost right and is wrong by one padding step.

**What the fixed render shows, which is worth knowing before the device test.** The title bar's
*material* still bleeds up under the Dynamic Island while its *content* sits below it -- SwiftUI
extends a background that is flush against a safe-area edge, which is the standard bar idiom and
is what a reader expects. The footer does not bleed at the bottom, because its 8pt gap holds it
off the edge, so the page colour runs under it to the bottom of the screen. Both are right.

**56. No screenshot had ever been drawn with the app's accent color.** The app tints its whole
hierarchy through `ishiTheme`, which the harness never applied, so controls in every capture
rendered in SwiftUI's default blue and green -- colours the app does not use. The evidence is the
toggles in Reader-18. The scrub bar's slider is the exception and not evidence of this: it sets
`.tint(IshiTheme.accent(...))` itself, because it sits on the chrome surface rather than on the
page, so it was already drawn in the accent.
Only the settings screenshots looked right, because that screen varies the accent deliberately and
so applies the modifier itself. Now applied in the harness, outermost, so a screen setting its own
accent still overrides it from the inside. The second defect this phase found in the instrument
rather than in the app, after the missing safe area.

**57. The determinate sweep ring had no track.** It drew a trimmed `Circle` and nothing behind
it, so at 62% it was a bare arc floating beside the text -- a stray bracket rather than a ring
three-fifths full, with nothing on screen to say how much of a whole it stood for. Two lines: a
second circle at a quarter opacity underneath. Found by reading the gallery captures side by
side, which is what that gallery is for.

**58. UI strings are American, because Android's are.** The reader sheet said "Use the
publisher's colours" two rows above a segmented control reading "Center" -- the enum labels having
been deliberately matched to Android's `PositionSlot.CENTER` and friends. Android's own settings
drawer says "Accent color", so American wins and the three British strings on this side
("colours" twice, "Accent colour") are now American too. Code comments stay as they are: they are
prose for whoever reads the source, not strings the reader sees.

**59. The indeterminate sweep spinner is faint on a dark theme, and is left that way.** A
`ProgressView`'s activity indicator draws its segments at graduated alpha, so a yellow-on-black
theme renders it as dim olive. Replacing it with a hand-drawn rotating arc would fix the colour --
but it would need `@State` and a repeating animation, which is exactly what makes a snapshot
non-deterministic, and the state lasts only as long as one SQLite read: `loadingProgress` is nil
only between `markLoading()` and the sweeper's first progress report. A flaky harness is a worse
trade than a faint sub-second spinner.

## Phase 4 outcome (annotations)

| Slice | What it covers | State |
|---|---|---|
| 4a | The local-first store for one id-keyed list, and the repository over it | done |
| 4b | The palette, and the controller that keeps the page decorated | done |
| 4c | The selection menu, and the colour popover it opens | done (Note waits for 4e) |
| 4d | The annotations panel: rows, filter, book-order sort, jump + flash | done |
| 4e | The note editor | done |
| 4f | Book detail's own annotations section, and the Markdown export | done |

**Complete, with `IshiReader-0.4.0-unsigned.ipa`.** Highlights in five colours, bookmarks, notes,
the panel with its filter, book-order sort, jump and flash, the system selection menu, the detail
screen's section and the Markdown export, all green on `check` and reviewed in `snapshot` light
and dark. What remains is the half no CI can reach: a real selection on a typeset page, the
decoration anchored to it, the swipe affordances, and the safe area on a device with a notch.

**Phase 1 already built the hard half of the data layer.** `AnnotationModels.swift` has all three
item shapes with their `locator` left as an opaque `JSONValue`, `IshiAPI` has the nine routes, and
`IshiDatabase` has both `annotation_cache` and `annotation_outbox`. Nothing in 4a is a new
decision; it is the wiring those three were written for.

**What Phase 5 keeps.** The store below is local-first and pushes opportunistically, so an
annotation made offline is never lost -- but the *retry* is Phase 5's: Android's
`AnnotationsSyncWorker` drains the outbox on a WorkManager job, and the iOS equivalent is a
`BGTaskScheduler` drain that belongs with the rest of the offline work. Until then a queued write
is retried the next time the panel is opened for that book, which is the same mechanism Phase 2's
positions use and is honest about what it does not do.

### Things worth recording

**60. "Notes with Markdown rendering" was wrong in this plan's own phase table.** Android never
renders a note's Markdown. `AnnotationRows.kt` draws `row.noteText` in a plain `Text`, and
`NoteEditorDialog` shows an `OutlinedTextField` or a plain `Text`; the only place Markdown means
anything is `buildAnnotationsMarkdown`, which builds the *export* document. So Markdown is a
storage and export convention that neither client parses. SwiftUI would render it for free --
`Text(.init(note.text))` treats its string as Markdown -- and that is exactly the kind of free
improvement that makes the two clients disagree about what one note looks like: a note reading
`*hello*` would show asterisks on Android and italics here. Parity wins; notes are drawn as plain
text, and the table row above says so.

**61. The decoration API diffs against the last list on this side too -- but Android's
force-clear trick does *not* port, and I had written down that it did.** The diff half is the
same: `apply(decorations:in:)` is documented as "declare the current state" and runs
`DiffableDecoration.changesByHREF(from:)`, a DifferenceKit `StagedChangeset` against the group's
previous list, so re-submitting an identical list is silently a no-op exactly as in Kotlin. I
recorded from that -- reading the protocol and the diff, and no further -- that clearing the group
first would therefore turn the second call into a list of insertions, as it does on Android.

Reading `EPUBNavigatorViewController`'s own implementation says otherwise. `apply` **cancels the
group's pending task** before starting a new one, and that task is what writes the group's new
baseline (`self.decorations[group] = target`, after an `await self.initialized()`). So a clear
immediately followed by an apply is cancelled before it ever records the empty list: the second
call diffs against the original list after all, finds nothing changed, emits no JavaScript, and
the re-push is the exact no-op the clear was there to prevent. Writing the clear-then-apply would
have produced code that looks like Android's, reads as correct, and does nothing.

**What works instead is a generation counter in `userInfo`.** Bumped on a forced re-apply and
carried by every decoration, it makes each one unequal to the copy the navigator holds, which the
diff reports as an update per item -- and `update()` in `decorator.js` is `remove()` then `add()`,
so it builds the DOM range a re-push exists to build. Nothing leaks to the page: `userInfo` is
documented as "context data specific to a reading app. Readium does not use it", and
`Decoration.jsonObject` serialises only id, locator and style. It is a diff trigger and nothing
else.

**Which also makes decoration equality load-bearing, tint included.** A tint built by wrapping a
`SwiftUI.Color` is a wrapper whose equality is its own business; two `UIColor`s built from the
same components in the same space are reliably equal. The palette builds from components for that
reason, and a test asserts that an *unforced* redraw leaves the decorations equal -- without it,
every page turn would rewrite every decoration on the page.

**How much this matters is smaller than on Android, and worth knowing before the device test.**
The Swift navigator replays the stored decorations for a spread's own hrefs when that spread
loads, as `.add` changes, so a chapter loaded later is decorated without any re-push at all. The
forced path is a defence against the narrower window -- decorations submitted while a spread is
mid-load -- not the main mechanism.

**62. There is no action mode here; the selection menu is the system edit menu.** Android
replaced the web view's action mode wholesale with `AnnotationSelectionActionModeCallback`, which
is why it had to add its own "Copy" item back -- the custom callback suppressed the stock one. The
toolkit's iOS hook is different in kind: `EditingAction(title:action:)` *adds* an item to the
native menu and dispatches it through the responder chain, so Copy, Look Up, Share and Translate
stay exactly as iOS draws them and only Highlight, Note and Bookmark are ours. They land first in
the menu, `EditingActionsController.buildMenu` inserting them `atStartOfMenu: .standardEdit`.
`ReaderHostController` was added in 3c for precisely this: a custom action's selector has to be
found on a responder *wrapping* the navigator.

**66. What the screenshot review found this phase: four defects, two of them in the instrument
again.** The discipline that carried Phase 3 carried this one.

* **A decoration tint is a fill behind text, not a colour to draw with.** The panel's note badge
  used `AnnotationTint.note` so the panel and the page would agree on what a note looks like.
  `#B0B0B0` on white is about 2.2:1 -- a smudge where the bookmark's orange was an icon. Notes use
  the ordinary secondary content colour now; the page keeps its neutral tint, where it is a fill
  under text and perfectly legible.
* **The row's meta line lost its timestamp.** Chapter, place in the book and time do not fit on
  one caption line at phone width, and the third was always the one cut: "Last edited Dec 8, 2025
  at..." says less than nothing. Two lines. Android truncates the same way and is not followed.
* **The note editor's field swallowed the sheet.** A `TextEditor` takes every point offered, so a
  `minHeight` let it fill the screen and pushed "Delete note" to the bottom -- where the keyboard
  would have covered it anyway. Bounded instead, which also puts the quote, the note and its
  controls in one block. Its quote was five points left of the note, too: `TextEditor` insets its
  own text and a plain `Text` does not.
* **The detail screen's new section was below the fold** -- the first capture showed the header
  and nothing of what the case was for. The harness renders one screen rather than a scrolled
  page, so that case now uses a sparse book.
* **The highlight-card fixture disagreed with itself.** It drew the passage inside the safe area
  while the card, which is anchored in the navigator's coordinates, ignores it -- so the two were
  a Dynamic Island apart in the picture. A fixture fault that looked exactly like a layout fault,
  which is the third time this phase a picture has accused the app of the instrument's mistake.
* **Three annotations at one spot.** The second pass caught the detail fixture handing all three
  rows the same locator: every row read "14.0%" while the chapter titles beside them said two,
  three and five, and the book-order sort had nothing to sort by, so what the picture showed was
  the id tiebreak. A fixture that agrees with itself is the whole point of taking the picture.

One thing the review looked at and left alone: with the app in dark mode and the book's own theme
light, the card is a dark surface floating on a white page. That is the same call the scrub bar
makes -- a control is drawn in the app's chrome, page furniture in the book's colours -- and
Android's popover uses its own `colorScheme.surface` for the same reason.

**65. Jumping into a book at an annotation is a reader change, not an annotations one, and is
not in this phase.** Android's detail-screen rows call `onJumpToLocator`, which opens the reader
at that locator. Here the reader always opens at the saved position, so honouring that would mean
teaching it to accept a target -- and then deciding what the first `locationDidChange` does with
the saved position, since opening at an annotation and immediately saving it would move the
reader's actual place in the book. The clean answer is probably to open at the annotation with the
*saved* position in the return bar, which is exactly the affordance the bar exists for; but it is
a change to how a book opens, it cannot be checked without a device, and it is not what Phase 4
was for. The section here edits and deletes; it does not jump.

**64. A sheet presented off the existence of its own content must not dismiss itself.** The note
editor is presented when `noteDraft` is non-nil, and dismissing it clears the draft through that
same binding. Saving starts a task that reads the draft when it *runs*, so a `dismiss()` next to
the save call is a race the save loses: the draft is nil by the time the task reads it, and the
note is silently dropped. The buttons therefore do not dismiss at all -- saving and deleting clear
the draft themselves, which closes the sheet -- and only Cancel calls `dismiss()`, where
discarding is the whole intent. Caught by reading the order of the two, not by a test: every test
here calls the controller directly, and a test that drove the button would have had to assert on
SwiftUI's dismissal timing to catch it.

**63. The panel sorts in book order, not by when things were made.** `buildRows` sorts on
`locations.position`, then `totalProgression`, then `progression` -- so the list reads as a
walk through the book, and the toggle reverses that rather than switching to newest-first.
Timestamps are shown per row but never sorted on. The export is the opposite and deliberately so:
`buildAnnotationsMarkdown` sorts by `createdAt`, oldest first, because a document of one's own
notes is a record of writing them.

---

## Phase 5 progress (offline + sync)

| Slice | What it covers | State |
|---|---|---|
| 5a | One drain over every outbox there is, and the state a UI can watch | done |
| 5b | When it runs: foreground, sign-in, network restore, and a background bonus | done |
| 5c | Downloads that report their bytes, and what is on disk | done |
| 5d | Offline: the flag, dimmed covers, the downloaded-only filter, the rings | done |
| 5e | Settings' downloaded-files section, and an explicit delete | done |
| 5f | Seeding a downloaded book's caches before it is opened | done |
| 5g | Migrate Book Data | done |

**Most of the hard half already exists, written during Phases 1-4 against this phase.** Every
outbox table is in the v1 schema, `PositionRepository` has `flushPending`/`hasPendingPositions`,
`LibraryPrefsRepository` has `flushPendingPatch`/`hasPendingPatch`, `AnnotationsRepository` has
a per-book `applyOutbox`, `BookCoverCard` takes an `isDimmed`, `AppPreferences` has
`showDownloadedOnly`, and `BookDownloadRepository` has the directory, the listing and the
delete. What this phase adds is the part none of them can do alone: something that decides *when*
to push, a download that reports its bytes, and the screens that show both.

**What this phase does not cover, because its data does not exist yet.** The reading-time,
listening-time and AniList outboxes have tables and no repositories -- they belong to Phases 6
and 8, which will register with the same coordinator rather than growing a second one. Android's
`LibraryMetadataPrefetcher` seeds nine caches; the iOS one seeds the three that exist.

### Things worth recording

**67. Byte progress did not need the rewrite finding 46 feared.** That finding deferred download
progress on the grounds that it meant a session-wide `URLSessionDelegate`, which would have
replaced the async `download(for:)` convenience and every call built on it. It does not:
`download(for:delegate:)` takes a delegate for **one task**, so the async path is untouched and a
caller that wants no progress creates no delegate at all. The deferral was still right -- nothing
before Phase 5 needed the number -- but the reason given for it was wrong.

**68. A progress callback can outlive the download it belongs to.** Progress arrives on a
`URLSession` delegate queue and hops onto the repository actor, and nothing orders those hops
against each other or against the download finishing. A hop that lands after the finish re-adds
the book to the active list with nothing left to remove it, and the ring spins for the rest of the
session. Both guards in `report` exist for that: a book not in `inFlight` is ignored outright, and
an update with fewer bytes than the one already published is dropped as a reordered older one.

**69. An `EnvironmentKey`'s default cannot be main-actor-isolated.** `BookAvailability` started as
a `@MainActor @Observable` class, which is what it morally is. An `EnvironmentKey`'s `defaultValue`
is a static property with no isolation at all, so it cannot build one -- and marking the
initialiser `nonisolated` does not help, because a nonisolated initialiser may not write isolated
stored properties either. The class is therefore unisolated and the one method that writes *after*
an await is marked `@MainActor`, which is where the hazard actually was.

**70. A `GraphicsContext` rotates about its origin, not its centre.** Compose's `rotate` defaults
to the centre of the drawing area, so Android's sync ring is a one-liner. The straight port swings
the arc around the top-left corner of the avatar instead. Translate, rotate, translate back.

**71. Two rings at the same weight are one ring.** Drawn three points apart in the same stroke and
the same colour, the download and sync rings merged into a single thick gold line at the 28pt size
they actually ship at -- legible only in the blown-up half of the same screenshot. They are now
deliberately unalike: the download ring is heavier, has a track behind it and sits tight against
the avatar; the sync ring is thin and further out.

**72. The sixth section of six is a section no picture can show.** The downloads section sits
below the account, theme, accent, cover-size and shelf sections, and the harness renders one
screen rather than a scrolled page -- so capturing it through `SettingsList` produced a picture of
everything except the thing being reviewed. Same fault as Phase 4's detail section, and the same
fix the settings sheet itself already uses: `DownloadsSection` is its own view, and the screenshot
renders it alone.

**73. The harness runs `.task` now, and a screen that loads in one renders as its spinner.**
Finding 5 recorded that `ImageRenderer` runs neither `onAppear` nor `.task`. That is still true of
`ImageRenderer` and no longer true of this project: Phase 2 moved the harness onto a real
`UIWindow` with a `UIHostingController`, which has a view lifecycle, so `.task` starts -- and the
picture is taken immediately, while it is still running. Every capture of the migration flow came
back as the spinner it shows for its first instant. The fix is the split `SettingsList` already
uses and now has a sharper reason for: a presentational inner view with no loading of its own, and
the loading on the wrapper.

**74. A confirmation that names both books says nothing when both books have the same name.**
Android's reads "overwrite <destination>'s data with <source>'s", which is clear in the abstract
and useless in the only situation that brings anyone to this screen: a metadata edit has listed
one book twice, so both names are the same word. The confirmation shows the two as rows now, each
carrying the date it was added -- the one thing that actually distinguishes them -- and the
sentence stopped trying to identify them by title. The picker rows carry it too, for the same
reason one step earlier.

**75. A picture with no type in it cannot answer a question about type.** The highlight card's
captures drew the page as grey capsules, on the reasoning that the real page is a web view no
harness can render -- which is true, and does not follow. Two of the three things that picture
exists to show are about type: whether a pastel fill leaves the words under it readable, and
whether the fill fits the line it sits on. Neither could be seen, and the capsules looked enough
like a page that nobody asked. `CardOverAPage` now sets real prose in the reader's own serif at
its own line height, wraps it to the device width with the same `UIFont` it draws with, and puts
the fill behind actual words -- including a run that crosses a line break, which is one rectangle
per line as the web view draws it too. The real decoration's corner radius and inset are still
device-only, and the file says so.

**76. Nobody set the decoration alpha on this client, so three clients tinted the same five
colours differently.** Android sets `ANNOTATION_DECORATION_ALPHA = 0.45` and its comment explains
why it has to: the decoration template renders a tinted decoration's background at that alpha and
overrides whatever alpha the tint colour carries, so it is the only place the fill opacity can be
set from. iOS passed no `decorationTemplates` at all and took the Swift toolkit's own default,
which is not 0.45 -- the same highlight was quietly fainter here than on the phone it was ported
from. Found by asking what the stand-in page above should fill a highlight at, which is a question
the capsule version never raised.

**77. The one card that floats over the book was wearing the app's clothes.** With real type
under it, the first capture showed a dark slab on a white page: `HighlightColorPopover` used
`.regularMaterial` and `IshiTheme.onSurface`, so it followed the app's appearance while the page
followed the reading theme -- two settings that are deliberately independent here. The chapter bar
and the position bar either side of it already take `ReaderPageColors`; the website settles it
outright, `.selectionPopover` being `background: var(--th-theme-background); color:
var(--th-theme-text)`. It takes the page's colours now, and opaquely: the light capture had the
sentence behind the card legible through it, which is not a card.

## What the server source settles (read from Ishi-Read, not inferred)

The Ishi-Read server source is available locally and is the authority for anything the Android
client only implies. Reading it corrected several assumptions made earlier in this plan.

**Annotation item shapes are client-defined, not server-validated.** `listStore.ts` requires only
`{ id: string }`; `upsertItem` stores whatever JSON the client sends. So the real contract lives in
the website's `src/lib/userData/annotationTypes.ts`, and the Android models match it exactly. iOS
must match too, or annotations will not interoperate between clients:

| Type | Fields |
|---|---|
| `StoredHighlight` | `id`, `locator`, `color`, `createdAt`, `chapterTitle?` |
| `StoredBookmark` | `id`, `locator`, `createdAt`, `chapterTitle?` |
| `StoredNote` | `id`, `locator`, `text`, `createdAt`, `updatedAt?`, `chapterTitle?` |

`color` is a swatch id (`"yellow"`/`"green"`/...), not a hex value. `chapterTitle` is resolved once
at creation from the TOC and is optional only because older annotations predate the field.

**Timestamps are fractional epoch milliseconds** -- `addedAt: 1792043090364.5405`, straight from
JavaScript. Decode every timestamp as `Double`. An `Int`, or a `Date` with a default strategy,
will throw.

**`locator` and `libraryPrefs` are opaque pass-through JSON.** Kotlin holds them as `JsonElement`
and never parses them. Swift needs the same: a `JSONValue` enum that round-trips losslessly.
Modelling a locator as a strict struct would silently drop fields the website wrote, corrupting
reading positions for anyone using both clients.

**Visibility tags filter `/api/books` per user.** `visibilityTags.ts` scopes the library: a user
holding no tags sees everything, a user holding tags sees only matching series/books, and admins
always see everything. It is transparent to a reading client, and since iOS ships no admin
panel at all (below), tag administration is simply out of scope here.

**Nine server routes the Android client never calls**, worth knowing before declaring parity:

- `api/admin/visibility-tags`, `.../{id}`, `api/admin/visibility-assignments` -- tag administration
- `api/userdata/settings` -- per-user settings blob, separate from `library-prefs`
- `api/dictionary` -- **server-side offline dictionary lookup (POST `{text}`)**
- `api/proxy`, `api/setup`, `api/verify-manifest`, `api/users/{id}/avatar`

Two of those change decisions recorded above:

1. **The dictionary divergence was overstated.** This plan said iOS would fall back to the system
   Look Up sheet because Android's `ACTION_PROCESS_TEXT` has no iOS equivalent. But the server
   offers `POST /api/dictionary`, which is what the *website* uses. iOS should call that for real
   website parity, with the system Look Up sheet as a secondary action rather than the substitute.
2. **Reader settings sync is a deliberate non-feature.** The website syncs only `theme` and
   `fontFamily` via `/api/userdata/settings`; size, spacing and layout stay device-local on
   purpose, since phone and desktop reading preferences legitimately differ. Android has not wired
   even the narrow sync yet. iOS should match Android (local-only) and treat theme/fontFamily sync
   as the same deferred follow-up, not a parity gap.

---

## Architecture decisions

| Android | iOS | Why |
|---|---|---|
| Jetpack Compose | SwiftUI | Only sane choice; `@Observable` ViewModels map onto the existing `*ViewModel.kt` split |
| Readium Kotlin toolkit 3.1.1 | [Readium swift-toolkit](https://github.com/readium/swift-toolkit) **3.11.x** via SPM | Direct analog. Pin stable 3.11.x — **not** the 4.0.0-alpha. Covers EPUB reflowable + fixed-layout, CBZ/comics, PDF, audiobook |
| Room + KSP | **GRDB.swift** | Not SwiftData. Explicit SQL + migrations port 1:1 from the DAOs, run headlessly in tests, and fail loudly — all of which matter enormously with no debugger |
| Retrofit + OkHttp | URLSession + `Codable` | `ApiService.kt` transcribes mechanically into an `Endpoint` enum |
| `PersistentCookieJar` | `HTTPCookieStorage`, nothing else | Server uses cookie sessions. The Keychain this row originally called for turned out to be unnecessary — see Phase 1 outcome |
| WorkManager | `BGProcessingTaskRequest` + foreground/network-restore drain | See caveat below |
| Media3 / ExoPlayer | `AVPlayer` + `AVAudioSession(.playback)` + `MPNowPlayingInfoCenter`/`MPRemoteCommandCenter` | `UIBackgroundModes: [audio]` is an Info.plist key, **not** a restricted entitlement — works unsigned |
| Coil | `AsyncImage` + a small disk cache | |
| DataStore | `UserDefaults` | Server URL, "was logged in", downloaded-only toggle. No session state: that is the cookie |
| **Hand-maintained `.xcodeproj`** | **XcodeGen `project.yml`, generated in CI** | The single most important decision — see below |

**Deployment target: iOS 17.0.** Readium's floor is 15.0, but 17 unlocks `@Observable`, mature
`NavigationStack`, and scroll APIs, and removes a large amount of back-compat branching that would
be expensive to debug blind. iOS 17 covers iPhone XS (2018) and later. Drop to 16.0 only if a
specific target device requires it.

### Why XcodeGen is load-bearing

An iOS `.app` bundle requires an `.xcodeproj`; SPM alone cannot produce one. Hand-editing a
`project.pbxproj` on Windows without Xcode to validate it is the fastest way to kill this project.
Instead: `project.yml` is the committed source of truth, the `.xcodeproj` is gitignored, and CI
runs `brew install xcodegen && xcodegen generate` before `xcodebuild`. Because XcodeGen globs
source directories, **adding a Swift file never requires touching project metadata.**

### WorkManager → iOS caveat (real behavioural divergence)

`BGTaskScheduler` is opportunistic and unreliable, and markedly worse for a sideloaded app that
periodically expires. The local-first outbox (`AnnotationOutboxDao`, `Pending*Entity`,
`SyncScheduler`) must therefore treat **foreground-entry and network-restore as the primary drain
triggers**, with `BGProcessingTaskRequest` as an opportunistic bonus — not the reverse. Port the
reconcilers (`PositionReconciler`, `ReadingTimerReconciler`, `ListeningTimerReconciler`) as pure,
unit-tested functions so this scheduling difference cannot corrupt data.

### Platform divergences to accept

- **Dictionary lookup** — superseded; see “What the server source settles” above. Android’s
  `ACTION_PROCESS_TEXT` app-picker has no iOS equivalent, but the server exposes
  `POST /api/dictionary`, which is what the website itself uses — so iOS calls that, with the
  system Look Up sheet as a secondary action rather than the substitute. `ReaderSettingsSheet`’s
  per-device dictionary-app picker still disappears on iOS.
- **Volume-button page turning** — no public API. Achievable by KVO on
  `AVAudioSession.outputVolume`; App Store would reject it, SideStore does not care. Ship it
  behind a setting, as on Android.
- **Cleartext HTTP** — the Android manifest sets `usesCleartextTraffic="true"` because users point
  the app at bare LAN IPs. The iOS equivalent is `NSAppTransportSecurity` →
  `NSAllowsArbitraryLoads: true` in Info.plist. **Easy to forget and the app is unusable without
  it.**
- **Save image** — `MediaStore` → `UIImageWriteToSavedPhotosAlbum` with
  `NSPhotoLibraryAddUsageDescription`. `FileProvider` clipboard sharing → `UIActivityViewController`.
- **Never use** App Groups, Push Notifications, or iCloud — those need real entitlements and will
  break free-Apple-ID signing.

---

## Replacing the Mac: three CI workflows

These are the compensating controls for having no local toolchain. Build them in Phase 0.

**1. `.github/workflows/check.yml` — the inner loop (every push)**
- `xcodegen generate` → `xcodebuild build -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO`
- `xcodebuild test` on an iOS 17 simulator for the unit-test target
- Cache SPM checkouts and DerivedData aggressively; pipe through `xcbeautify` so failures are
  readable at a glance
- Target: under 5 minutes warm. This is your compiler — its latency sets the pace of the project.

**2. `.github/workflows/snapshot.yml` — your replacement for previews and the Simulator**
- Boots a simulator, runs a snapshot-test target
  ([swift-snapshot-testing](https://github.com/pointfreeco/swift-snapshot-testing)) over every
  screen in light and dark, and uploads the PNGs as workflow artifacts
- **This is the only way you will see your own UI.** Treat it as mandatory infrastructure, not a
  nice-to-have. Add a snapshot for each screen as it lands.

**3. `.github/workflows/release.yml` — unsigned IPA on tag push**
```
xcodebuild archive -scheme IshiReader -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/IshiReader.xcarchive \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""
mkdir -p Payload && cp -R build/IshiReader.xcarchive/Products/Applications/IshiReader.app Payload/
zip -r IshiReader-unsigned.ipa Payload
```
Attach to a GitHub Release. SideStore installs directly from the release asset URL.
[`misaka310/ios-sidestore-deploy`](https://github.com/misaka310/ios-sidestore-deploy) is a working
reference for this exact shape.

### If a university library Mac is available

Opportunistic Mac access is a genuine bonus and would meaningfully de-risk Phases 3 and 7 (Readium
navigator integration and comic gesture handling), where blind development hurts most. It does not
change the structure above: CI stays the compiler, phases stay small. Establish four things before
planning around it, because managed campus machines usually fail at least one:

1. `xcodebuild -version` -- is Xcode actually installed? At 15+ GB, labs often skip it.
2. Admin rights, or at least permission to run a downloaded binary. Admin is **not** required:
   XcodeGen ships a prebuilt release zip and the Simulator runs as a normal user.
3. **Does the home directory survive logout,** or is the machine frozen/wiped per session? This is
   the usual dealbreaker.
4. Session length, and whether USB is permitted (only matters for Xcode-based install/debugging;
   SideStore installs need no Mac at all).

If it has Xcode and persists files, schedule Phase 3 and Phase 7 work around sessions on it. If it
is a wiped kiosk with short sessions, treat it as an occasional luxury and keep the CI-only loop as
the real plan.

**Supporting discipline, since you cannot debug:**
- **Capture real API fixtures now.** `curl` all ~70 endpoints against your live Ishi-Read server
  from Windows, commit the JSON under `Tests/Fixtures/`, and assert every `Codable` model decodes
  them. This verifies the entire API layer with zero device time and catches the single most
  likely class of silent failure.
- Port pure logic (`PageCountSweeper`, `LocatorProgression`, `ReadingSpeed`, stats aggregation,
  all reconcilers) as testable free functions with tests written alongside.
- `.gitattributes` with `* text=auto eol=lf` — Windows CRLF leaking into shell scripts or
  `project.yml` will break CI confusingly.
- Commit small and push often. A 400-line commit that fails to compile is far harder to unpick
  from a log than four 100-line commits.

---

## Deliberately out of scope

**The admin panel is not being ported.** Android has one (`AdminScreen.kt`, 756 lines, plus a
592-line view model and most of the `api/admin/*` surface); iOS will not, for now. It is the
largest single feature that no ordinary reader ever opens, and dropping it also removes the
visibility-tag question entirely — tag administration is admin-only, so there is nothing left
to decide. Server-side visibility filtering still applies to iOS users transparently, exactly
as it does on Android.

This is the only change so far to the original “full feature parity” scope. It can be revisited
once the reading experience is complete; nothing else depends on it.

---

## Phased delivery

Every phase after 0 ends in an installable IPA, so parity is approached through a working app
rather than a long dark period.

| # | Phase | Covers |
|---|---|---|
| **0** | **Pipeline proof** | New public repo, `project.yml`, three workflows, hello-world IPA **installed on-device via SideStore**. Stop here until it works. |
| 1 | Foundation | All `Codable` models from `data/model/`, `APIClient` + `Endpoint` (from `ApiService.kt`), GRDB schema + migrations from `IshiReaderDatabase.kt`, cookie-backed session, theme/gold accent from `Theme.kt`. Fixture tests for every endpoint. **See Phase 1 outcome.** |
| 2 | Shell + library | `LoginScreen`, user picker, `MainTabsScreen` tabs, library grid + search + sort, `BookCoverCard`, Home's four derived shelves, book detail, series view, shelves with emoji icons, settings. Reading position's conflict rule came early, because Home needs it. **See Phase 2 outcome.** |
| 3 | EPUB reader | `EPUBNavigatorViewController` via Readium, position save/restore + time-based resolution + return-to-position bar, TOC panel with page numbers, reader settings sheet, chrome tap/fade, safe-area + notch handling, dynamic page count. Largest single phase — `ReaderActivity.kt` alone is 2,490 lines. **See Phase 3 outcome.** |
| 4 | Annotations | Highlights with colour picker, bookmarks, notes (stored and exported as Markdown, drawn as plain text — see finding 60), annotations panel with jump + flash animation, selection menu. **See Phase 4 outcome.** |
| 5 | Offline + sync | Book downloads, per-book status rings, delete-local, full offline entry, outbox + reconcilers, foreground/BGTask drain, migration tooling. |
| 6 | Audiobooks | AVPlayer engine, lock-screen/Control Center transport, chapter-aware scrub bar with ticks, chapter list, listening-session tracking, square cover handling. |
| 7 | Comics / CBZ | Readium fixed-layout/image navigator, `ComicInfo.xml` reading-progression + RTL, pinch-zoom and double-tap. **Risk:** Android needed a patched navigator fork for this; iOS will have its own distinct bugs. |
| 8 | Stats, tracking | User stats screen + weekly chart, reading/listening timers + sheets, colour-wheel accent picker, AniList connect (PIN flow via `ASWebAuthenticationSession`) + progress tracking, image viewer overlay, update check. **No admin panel** — see “Deliberately out of scope”. |
| 9 | Release polish | App icon, launch screen, release notes, version/update-check parity with `UpdateCheckRepository`. |

**Expected duration: multiple months.** Full parity is ~24.5k lines of which roughly three
quarters (`ui/` 11,636 + `reader/` 4,518 + `audiobook/` 1,604) is a genuine rewrite rather than a
transcription. The CI-only loop makes each line slower to land than it would be on a Mac. If that
timeline becomes a problem, the lever to pull is scope (ship Phases 0–4 as v1), not speed.

---

## Verification

**Phase 0 gate (do this first):**
1. Tag the repo; confirm `release.yml` produces `IshiReader-unsigned.ipa` as a release asset.
2. Install it on the iPhone through SideStore and confirm it launches.
3. Confirm `check.yml` runs under ~5 min warm and `snapshot.yml` uploads readable PNGs.

**Per phase:**
- `check.yml` green: compiles for device + unit tests pass.
- Fixture tests cover every endpoint the phase touches.
- Review `snapshot.yml` artifacts for each new screen, light and dark, before calling it done.
- At milestone phases (0, 2, 3, 5, 6, 9) install the IPA and exercise it against the live
  Ishi-Read server. Not every phase -- each install consumes one of 10 App IDs per rolling week.
- Cross-check behaviour against the Android app side by side — it is the spec.

**Watch specifically for:**
- Session cookies surviving app restart and a 7-day SideStore re-sign.
- Position sync agreeing with the Android app and the website for the same book and user.
- Audiobook playback continuing with the screen locked and showing correct lock-screen metadata.
- Outbox draining correctly after an offline session (airplane mode → read → reconnect).

## Risks

1. **No Mac is the dominant risk.** Phases 3 and 7 (navigator integration, gesture handling) are
   where blind development hurts most. Escape hatches, in order of preference: a university library
   Mac if it clears the four checks above; otherwise a few days of rented cloud Mac
   (Scaleway M1, ~€2.60/day) for those two phases specifically is the highest-value escape hatch —
   worth keeping in mind rather than ruling out. The mitigation that costs nothing is simply never
   letting uncompiled code accumulate.
2. **Readium Swift API drift** — pin 3.11.x exactly and read the migration guide before any bump.
3. **Free-Apple-ID friction** — 7-day expiry, 3 installed apps, 10 App IDs per rolling week. Keep
   the bundle ID stable so SideStore refreshes rather than re-registers.
4. **Comics navigator** (Phase 7) is the most likely phase to need upstream patches, as it did on
   Android.
