# LocalGhost (iOS)

The native iOS client for LocalGhost. The Android app (`app/android`) is the reference: where the
two differ, Android's behaviour and the box's code (`server/internal/secd`) are the contract.

## What it does

- **Enrolment.** Scan the box's QR (v2/v3 links, the rotating LGQR2 frames included), check the
  address and the fingerprint, enrol. The QR's private key goes into the Keychain as a key, beside
  its certificate, so the two make an identity TLS can present; the enrolment record keeps only
  the key's tag. All of it is on this device only and readable only while the iPhone is unlocked.
- **The channel** (`Core/Networking/BoxChannel.swift`). Mutual TLS: the box is trusted when the
  SHA-256 of the certificate it presents equals the fingerprint from the QR, and nothing else is
  trusted; the phone presents its identity. The challenges are answered on the task delegate as
  well as the session one, the same answer either way: Foundation hands a request's challenge to
  the task delegate and does not fall back when that method is missing (David's finding, pull
  request #19). No redirect is followed, nothing is cached. The box answers every refusal
  (locked, no session, a retired certificate) with the same 503 page, and the app says one thing
  for all of them: the box did not answer.
- **The unlock** (`Features/Box/BoxModel.swift`, `BoxView.swift`). The PIN to `POST /v1/unlock`,
  then a poll a second (`GET /v1/unlock/poll?run=`) showing each step, and the session token from
  the poll that says done, kept in the Keychain until it expires (two days).
- **The key replaced** (`Core/Security/DeviceKeys.swift`). Anyone who photographed the QR holds a
  copy of its key, so after the first unlock the phone makes a key of its own in the Secure Enclave (a
  Keychain key in the simulator, which has none), signs the proof `secd/rekey.go` asks for, and
  the box signs a certificate for that key. The phone confirms over the new certificate, the box
  retires the QR's, and its key is deleted here. The same once a day after an unlock, so a phone
  in use never reaches the end of its two-week certificate. A confirmation whose answer was lost
  is confirmed again at the next start; if the box had already retired the old certificate, the
  unlock is tried over the new one.
- **The app lock** (`Features/AppLock`). Once enrolled, nothing of the box is shown until iOS
  says it is the iPhone's owner: Face ID, Touch ID or Optic ID, and the iPhone's passcode when
  those fail or are not set up (`.deviceOwnerAuthentication`), as Android's gate. It asks by
  itself once each time the app comes up, and its button is the retry after a cancel. It closes
  whenever the app goes to the background, and a prompt still up then opens nothing when it
  answers. A biometric unlock of the iPhone in the last 10 seconds counts, as Android's
  10-second key window does. An iPhone with no passcode has nothing to check, so there the
  session is dropped and the box PIN is asked every time. While the app is not in front a cover
  hides it, so the app switcher's picture shows only the mark. Setup is not behind the gate.
  The check is LocalAuthentication's answer in the app; on Android it is a Keystore key that only
  opens after the check, which is stronger against a tampered phone. Binding the session in the
  Keychain to the same check (`SecAccessControl` with `.userPresence`) would close that gap.
- **The shell** (`App/AppShellView.swift`). Signed in, Android's drawer: the same destinations in
  the same groups. A screen that is not built yet says so.
- **One channel for the session** (`BoxModel.authenticatedClient`). Home and the chat share one
  pinned client from the first call after an unlock. It is let go at the lock, at forgetting,
  at a new unlock and when the device key is replaced. When the box answers a call as if it
  were down (502, 503) the status is asked once: refused too, the session is cleared and the PIN
  screen is back (not while the key is being replaced, when a refusal over the old certificate
  is expected). A session past its end goes back to the PIN without asking. A call can only go
  to the box's own origin (`BoxClient.address`).
- **Home** (`Features/Home`). `GET /v1/home`, `/v1/rates`, `/v1/news` each minute and
  `/v1/rates/fast` every five seconds while it is on screen: the prices, CRYPTO50, the brief,
  the day's stories, FOR YOU, what is next in the calendar. The weather is for where the iPhone
  is: the position is asked for when in use, to the kilometre, kept in memory, and sent to
  `/v1/weather` on the box and nowhere else. The last public answers are kept in Caches for the
  next launch (`HomeCache`); FOR YOU and the calendar are never written.
- **The phone fetches for the box** (`HomeFeedRefresher`). On a pull to refresh, when the box's
  feeds are half an hour old, the iPhone fetches the public sources the box lists
  (`/v1/fetch/list`) and hands the bytes over (`/v1/rates/fetched`, `/v1/news/fetched`), as the
  Android app does. Its own session: the system's trust, no cookie, no credential, no proxy,
  never the box's certificate or bearer. Only https, only public addresses, five redirects at
  most, each checked again (`HomePublicDestinationPolicy`, the box's own rule; an address in
  the NAT64 prefix is judged by the IPv4 address it carries).
- **Chat** (`Features/Chat`). `POST /v1/chat`, streamed; the saved conversations (open, rename,
  delete), stop, incognito, short/medium/long. Nothing of a conversation is kept on the phone.
  A link in an answer is text; a source opens only as http or https. A copied answer stays on
  this device and expires in ten minutes. No web search, attachments or voice yet.
- **Box status.** `GET /v1/status`: the daemons and the datastores.
- **Notifications** (`Features/Notifications`). What the box's daemons said in the last week,
  newest first (`GET /v1/notifications/list`). A tap opens the whole of it and tells the box it
  was seen; an ask is answered with one of the choices it offers; ✕ then `[ delete? ]` deletes
  it on the box; an alert about a service links to Box Status. Everything can be muted on the box
  for an hour, a day, a week or until turned back on (`/v1/notifications/mute`, scope `*`).
  Only while the app is open: there is no background check on iOS yet, so nothing appears on the
  lock screen.
- **Sync** (`Features/Sync`). SYNC sends the photo library to the box on a tap, as Android's
  CameraReader: the originals exactly as shot (`PHAssetResource`, iCloud originals brought down
  first), photos then videos, oldest first after where the box says this iPhone got to
  (`/v1/sync/cursor`, per device; a position more than a day ahead starts over). Each file is
  hashed as framed does (hex of the first 16 bytes of its SHA-256) and the box says which it
  already has (`/v1/frames/exists`); the rest is streamed from a temporary file
  (`BoxClient.upload`, `/v1/frames/upload` with `X-Ghost-Taken`), deleted as soon as it is sent.
  The cursor goes back to the box after each batch, never past now, and never past a file that
  would not go. Only while the app is open and in front; locking stops it. With limited access,
  only the chosen photos; with SYNC's switch on, the same run happens in the background. The calendar (a year either side, `/v1/calendar/upload`) and the
  contacts (all of them, `/v1/contacts/upload`) go on their own taps, read only, under this
  iPhone's device name; iOS's string ids become the box's numeric ones by hashing (`StableID`).
  Health goes on its own tap too (HealthKit, read only): the last thirty days by day under
  tallyd's metric names to `/v1/health/upload`, sleep under the day it ends with overlapping
  stretches counted once, as Android's HealthSync. Not in the background (iOS keeps Health locked
  while the phone is). The location trail (`LocationTrail.swift`), off until turned on in
  SYNC: significant moves (about half a kilometre) and visits, kept in a file readable after the
  first unlock until the box has them (`/v1/locations`, `{source: "iphone-…", points: [{ts, lat,
  lon}]}`), sent from SYNC and with the background check. Needs location Always. The folder it
  waits in is kept out of the iPhone's backups, iCloud's included. Not sealed with a
  trail key as Android's are (TrailSeal); the box takes plain points too. Not sent from iOS yet:
  voice notes.
- **Gallery and a day** (`Features/Gallery`). GALLERY is what the box archived, newest first,
  sixty at a time (`/v1/frames/list`, the cursor is the last row's time and hash), three across;
  a tap opens the larger picture (`/v1/frames/preview`) with its place, what the box saw in it
  and its tags. A clip shows its still: playing it is not on iOS yet. The pictures come over the
  pinned channel (`BoxClient.bytes`) and are kept in memory only (`FrameImages`, 400 at most):
  nothing of the archive is written to this iPhone's disk. A day (`/v1/day?d=`, opened from
  HOME's FOR YOU) is what the box wrote of it, with its photos and what the sheet counted.
- **Memories** (`Features/Memories`). What the box distilled and what the person wrote
  (`GET /v1/memories`), by kind as Android's chips; under "all" a day or an outing that is part
  of a trip shows by the trip, unless it is marked. A filter over every word. Writing one
  (`/add`), rewriting (`/edit`), marking ◆ (`/anchor`) and deleting for good after a second tap
  (`/delete`), with the box's limits (160 and 2,000 characters) checked first. Opening a page
  tells the box (`/open`) and lists what it is linked to and why, and a trip's parts
  (`?part_of=`). HOME's FOR YOU opens a memory by id.
- **Crypto, a coin, News, Weather** (`Features/Markets`), opened from HOME's cards. CRYPTO is
  Coinbase's rank list (first hundred) priced by the box: its fast lane, else its minute blend,
  else the list's own price (Android's `HomeText.merge`), each row with its week as a line
  (`/v1/rates/sparks`), the fast lane asked every five seconds while on screen. A coin's page
  (`/v1/coins/info`): its price, a line over a day, a week or a month (`/v1/rates/series`), what
  it is, and the markets the price was blended from, with why any was left out. NEWS is the
  box's stories, most reported first, with the brief on top; a story shows its outlets'
  headlines, which open in the browser (http and https only). WEATHER is Home's forecast in
  full: now, the next day hour by hour, the days ahead.
- **Integrations, Calendar, Contacts** (`Features/Integrations`). INTEGRATIONS lists what the box
  draws on (`/v1/sources`), each with its state and its page: where it draws from, the screen it
  opens, and the fetch that brings it from the mirror (`/v1/sources/fetch`, behind a
  confirmation; the page follows a running fetch every five seconds). NEWS FEEDS switches,
  removes (two taps) and adds the feeds the box pulls (`/v1/news/feeds`, https only). WIKIPEDIA
  searches the box's own copy and opens an article whole (`/v1/wiki`); the question never leaves
  the box. CALENDAR is what the box holds of a phone's calendar (`GET /v1/calendar`): the next
  thirty days by day, or what a search finds; HOME's NEXT card opens it. CONTACTS is the box's
  contacts (`GET /v1/contacts`), starred first, a tap shows the numbers, addresses and birthday.
  Each can be dropped from the box after a confirmation (`/forget`). This iPhone does not send
  its own calendar or contacts yet; what is shown is what an Android phone sent.
- **Plain JSON calls** (`Core/Networking/BoxRequests.swift`). The screens after Home and the chat
  go through `BoxRequesting` (`getJSON`, `postJSON`) on the same pinned channel; the tests answer
  them from a table of the box's JSON (`CannedBox`).
- **Settings** (`Features/Settings`). This device's enrolment address, box fingerprint, session
  deadline and device-key state (certificate expiry on iOS 18+); weather location (coordinates
  rounded to two decimal places before retention or sending), public feed
  fetching, chat answer length and thinking, reduced motion. These phone preferences take effect
  in the existing feature paths and persist across launches. Local app lock drops this phone's
  session. Confirmed `POST /v1/lock` also shuts down the box: `locked: false`, even with HTTP 200,
  preserves the session and reports failure. Forgetting requires confirmation and awaits cache
  invalidation before returning to setup. No session token or private key is displayed.
- **Permissions** (`Features/Permissions`). Camera and foreground location states, including
  denied, restricted and approximate access, with per-permission actions and app-settings recovery.
  Merely opening this screen requests nothing. State is re-read when the app becomes active.
  Local Network links to system settings and reports "Managed by iOS":
  [Apple exposes no general query for that grant](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).
  Photos, microphone, Health, contacts, calendar and notification access are not requested until
  their features exist.
- **About and the Glossary.** The Android app's words.
- **Forget this box.** Deletes the device key, its certificate and the session from this iPhone,
  and what the signed-in screens kept outside the Keychain: Home's cache and the chat last
  opened (`SignedInLeftovers`), the trail's waiting points with the name they were sent under
  (`TrailRecorder.forget`), the background's two switches and the notifications still shown
  (`BackgroundModel.forget`). The box still lists the iPhone until it is retired there. The
  order is what can be put back, first: the session, then the leftovers, and the keys and the
  enrolment last. A step that fails leaves a box still enrolled and locked, and the screen
  says so. An answer from the box that arrives afterwards changes nothing: a status read or a
  refusal from the old session is dropped, Home's retired cache writes nothing, and a key
  renewal that was on its way keeps none of what it is answered (`BoxModel.stillEnrolled`).
- **In the background** (`Core/Security/BackgroundWork.swift`, `Info.plist`). Two tasks, each the
  person's choice and off until turned on: the notification check (`BGAppRefreshTask`,
  `GET /v1/notifications`, the box's per-device push batch, shown as iOS notifications grouped by
  daemon; the switch is on NOTIFICATIONS and asks iOS first) and the photo sync
  (`BGProcessingTask`, the same run as SYNC's button; the switch is on SYNC). iOS decides when
  they run. They reach the box with the stored enrolment, key and session (`HeadlessBox`), so
  they stop when the session from the last unlock ends (two days) until the box is opened again.
- **CHECK-IN** (`Features/CheckIn`). The form, the last two weeks, the day as the box tells it, past
  check-ins and every voice note. The line sent to `/v1/notes` is Android's to the letter: the box
  reads it back.
- **Voice notes** (`Features/Voice`). 16 kHz mono WAV, one recorder for the whole app. A saved note
  waits on the iPhone, out of backups, until the box has it.
- **HEALTH** (`Features/Health`). What the box holds (`/v1/health/stats`), three pages deep: the
  kinds, one kind, one day with its heart rate.
- **MAIL** (`Features/Mail`). The box's own address: the folders, a search, one message with what the
  box concluded about where it came from, its attachments (saved through the Files sheet, never
  opened), the composer, and the set up (address, relay, records). A message's text is shown as
  text: nothing in it loads or opens.
- **BOX STATUS** (`Features/Box`). The daemons, the machine and the datastores, asked again every ten
  seconds while open; the archive's progress and the data feeds folded under the daemons that do
  the work; one daemon's own rows and its history on a tap.
- **SHADOW** (`Features/Shadow`). What `ghost.shadowd` named, each detector with its threshold and its
  mute, the catalogue, one chat's audit trail. Mail shows what was named about it.
- **CODES, CONNECTORS, Verify.** Codes says why a PIN is never changed from a phone, and names the
  enrolled devices. No connector is built on the box yet, and the screen says so. Verify shows the
  commit this build was stamped with and what iOS does not let anyone check.
- **The server's updates** (`Features/Updates`). On a tap the iPhone reads the public mirror, and on
  DEPLOY carries the release to the box, which checks the signature itself; roll back and the shelf
  too. The Met Office key is set beside it.
- **Where a notification leads** (`NotificationLink`). A tap, in the list or outside the app, opens
  what it was about once the app is open.
- **MAP** (`Features/Map`). Drawn by the app from what the box holds (the landmass, the coast, the
  roads and the water cut from OpenStreetMap), never by a map service: a tile asked of anyone else
  would say where the photos are. The base is drawn off the main thread as a picture and moved under
  the fingers; photos, names, the trail, the day's route and "you" are drawn over it. A question the
  box has about the trail is answered here, and a fix can be deleted once zoomed right in. Tiles are
  kept on the iPhone, readable only while it is unlocked, and go when the box is forgotten.
- **The chat's web search** (`Features/Chat/Web*.swift`). The box never goes online; this iPhone does,
  when the switch above the chat allows it. The box says what a question needs and writes the
  searches, both sides hold them to the same rule (nothing in the first person, no address, no
  phone number), DuckDuckGo or Brave with the person's own key answers, and the pages are read here
  and handed over. A page is a stranger's: HTTPS and public addresses only, four hundred kilobytes
  at most, and read in one pass whatever it is made of. A picture can be asked about (made small,
  its place taken out), and a question asked aloud lands in the field as words.
- **Clips** (`ClipPlayer.swift`). Played from the box a stretch at a time over the pinned channel;
  nothing is written to the iPhone.
- **The top of MEMORIES** (`MemoryTop.swift`). A jot for the journal, the note about me and my people,
  what the photos say I like, what is around me that fits it, and this day in other years; each asked
  of the box on a tap.
- **Your work** (`Features/Settings/WorkAccounts.swift`). Your public commits on GitHub and your Anchor
  Terminal account, linked in SETTINGS; the box reads them and keeps them as memories.
- **Sheets are covered too** (`hiddenFromSwitcher`). A sheet is above the cover the app draws when it
  leaves the screen, so each one carries its own.
- **PHRASES** (`Features/Phrases`). The language around you at this hour, from the same packs as
  Android's (`app/android/app/src/main/assets/phrases`, a folder reference: correct a phrase once and
  both apps have it). The country comes from the box or by hand; the voice is the iPhone's own.
- **The widget and the lock-screen card** (`LocalGhostWidgets`, a target of its own). Small and medium
  on the Home Screen, the wide card and the line above the clock on the Lock Screen. Away it is the
  phrase of the hour, at home the box's news, BTC and ETH and the weather; its settings can hold it
  to one. `PhraseGlance.swift` is in both targets and works out what shows; the extension reads what
  the app left in the App Group (`group.ai.localghost.app`) and reaches no network. NEXT and GOT IT
  work without opening the app, and SAY starts it behind the lock screen (hence the `audio`
  background mode). The news is refreshed when Home is read and on iOS's background wakes; the
  country changes when the app is opened, or on a wake if the trail is on.
- **MODELS** (`Features/Models`). The box's model, and Apple's on-device one (iOS 26, iPhones with Apple
  Intelligence) for when the box cannot be reached, or always if chosen. Its answers say they were
  written here, without the archive.
- **Readable after the first unlock.** Everything in the Keychain (the enrolment, the session,
  the device key and its certificate) is `AfterFirstUnlockThisDeviceOnly`: readable once the
  iPhone has been unlocked after it started, so the background work can reach the box, and still
  never in a backup or on another device. What an earlier build wrote unlocked-only is moved on
  the first launch (`KeychainMigration`); a key made in the Secure Enclave cannot be moved and is
  replaced at the next daily key renewal.
- **Reinstalling forgets too.** Keychain items outlive the app on iOS; the first launch after an
  install deletes whatever an earlier install left there (`InstallMark`).

Not built yet: tiles fetched ahead in the background. None of it has been tried against a box.

## Where things are

```
LocalGhost/
├── App/                  the entry point, the root view (setup, the box, credentials unreadable),
│                         the signed-in shell and its drawer
├── Core/
│   ├── Networking/       the channel to the box (the pin, the client identity, the calls), the
│   │                     chat's and Home's calls, the public feed fetch and its destination rule
│   └── Security/         the device keys, the rekey proof, the session, the install mark
├── DesignSystem/         the terminal look shared by every screen
└── Features/
    ├── About/            what the app is and what leaves the box
    ├── Box/              the unlock, the rekey, the signed-in channel, Box Status
    ├── Chat/             the chat and the saved conversations
    ├── Enrolment/        the QR link, the scanner, the setup screen
    ├── Glossary/         every word, plain and technical
    ├── Home/             Home, its cache, the position for the weather
    ├── Map/                  the map, its tiles, the trail on it
    ├── Permissions/      OS access state, rationale and system-settings recovery
    ├── Settings/         phone preferences, enrolment state and confirmed session controls
    ├── Shadow/               what ghost.shadowd named, and its settings
    ├── Updates/              the server's releases, the Met Office key
    ├── Verify/               what this build says about itself
    └── Voice/                the recorder, the notes waiting for the box
LocalGhostTests/          the same folders, a test file beside each feature
```

## Requirements

- Xcode 26 or later
- iOS 17 or later

## Build and test

Open `LocalGhost.xcodeproj` in Xcode, connect your iOS device or use a simulator from the command line:

```sh
xcodebuild \
  -project LocalGhost.xcodeproj \
  -scheme LocalGhost \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  test
```

Leave code signing on: the simulator build is signed to run locally (no team needed), and the
Keychain refuses an app with no signature at all, so the tests that store credentials fail with
`CODE_SIGNING_ALLOWED=NO`. CI runs the same command (`.github/workflows/ios.yml`) whenever
`app/ios` changes.

The app intentionally has no external dependencies.

## Releasing

What is in the tree for a release:

- The icon (`Resources/Assets.xcassets/AppIcon`, one 1024 px image, from Android's launcher ghost;
  `Resources/AppIcon.svg` is its source).
- The privacy manifest (`Resources/PrivacyInfo.xcprivacy`): no tracking, no data collected for
  the makers, `UserDefaults` for the app's own preferences (reason `CA92.1`) and those it
  shares with its widget (`1C8F.1`).
- `ITSAppUsesNonExemptEncryption = NO`: the only encryption is TLS through Apple's own APIs.
- Every permission's words (`INFOPLIST_KEY_NS…UsageDescription` in the project).
- CI builds the Release configuration for a device, unsigned, after the tests.

What only the Apple account can do:

1. Set the team (`DEVELOPMENT_TEAM`) and keep or change the bundle id (`ai.localghost.app`), and turn
   on HealthKit for it (the app's entitlements ask for it). The widget is `ai.localghost.app.widgets`,
   and both need the App Group `group.ai.localghost.app`: without it the widget has only phrases to
   practise.
2. Make the app record in App Store Connect; answer the privacy questions as "data not
   collected" (it goes to the person's own box, which the makers never see).
3. Raise `MARKETING_VERSION` (0.1 now) and `CURRENT_PROJECT_VERSION` for each upload, in the app
   and in the widget alike.
4. Archive with the commit stamped in, so SETTINGS › Verify this app can name it:
   `xcodebuild -project LocalGhost.xcodeproj -scheme LocalGhost -archivePath LocalGhost.xcarchive
   LG_SOURCE_COMMIT="$(git rev-parse HEAD)$(git diff --quiet HEAD || echo -dirty)" archive`. Then open
   the archive in Xcode, Distribute › App Store Connect, and TestFlight from there. (Product ›
   Archive works too; Verify then says "not stamped".)
5. Screenshots and the store text. A reviewer cannot use the app without a box: the review
   notes need a way in (a demo box reachable from Apple's network, or a video of enrolment).

