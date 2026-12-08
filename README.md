<p align="center">
  <img src="docs/logo.png" width="160" alt="TETRA Terminal logo">
</p>

<h1 align="center">TETRA Terminal</h1>

<p align="center">
  Your phone or PoC radio as a TETRA terminal.<br>
  Group calls with push-to-talk, private calls, text messages and location,
  over the Brew (TETRA Homebrew) protocol.
</p>

<p align="center">
  <a href="https://github.com/sebastianmadl/TetraTerminal/actions/workflows/ios.yml"><img src="https://github.com/sebastianmadl/TetraTerminal/actions/workflows/ios.yml/badge.svg" alt="iOS build"></a>
  <a href="https://github.com/sebastianmadl/TetraTerminal/actions/workflows/android.yml"><img src="https://github.com/sebastianmadl/TetraTerminal/actions/workflows/android.yml/badge.svg" alt="Android build"></a>
</p>

<p align="center">
  <img src="docs/screenshots/01-radio-heard.png" width="19%" alt="Radio screen while a station is heard">
  <img src="docs/screenshots/02-radio-talking-dark.png" width="19%" alt="Radio screen while transmitting, dark">
  <img src="docs/screenshots/47-call-keypad-dark.png" width="19%" alt="Private call with keypad">
  <img src="docs/screenshots/57-contacts-favourites.png" width="19%" alt="Contacts with favourites and speed dial">
  <img src="docs/screenshots/52-messages-unread.png" width="19%" alt="Messages with unread counters">
</p>

## What's new

### 1.9.5 (2026-12-08)

- PoC radios (Hytera P60): the status LED shows the state of the radio
  with the blink codes of a TETRA hand-held. Short green flash every 10 s:
  online. Steady green: a call is heard. Red: transmitting. Red blinking:
  connecting. Steady red: no connection. Orange blinking: an incoming
  private call. Orange: PTT refused, a new status from the dispatcher, the
  app starting. On by default; switch and flash interval (3, 5, 10 s)
  under Settings > Keys and accessories.

### 1.9.4 (2026-12-08)

- New switch "Tones over the media channel" (Settings > Calls and
  background > Messages): message, status and ring tones then sound like
  the radio audio, at media volume and also in silent mode, instead of as
  notification sounds.

### 1.9.3 (2026-12-08)

- Changing the talkgroup ends the call you are hearing: the radio is on the
  new group at once instead of staying on the old call until it is over.
- A status the dispatcher sends from the server to a group you are in
  becomes your own status too (brew-server 26.12.40 / public 1.22.39 marks
  it with `assign`). One a radio sends to the group is only shown.
- An assigned status has its own tone (three rising notes) on Android, PoC
  radios and iPhone, so it stands out from a text message.

All versions, with every detail: [CHANGELOG.md](CHANGELOG.md).

TETRA Terminal runs on iPhones, Android phones and Android PoC radios such as
the Hytera P60. It connects to a
[brew-server](https://github.com/ysamouhos/brew-server) and logs in as a
Terminal, the same way a radio behind a base station does. Everything
protocol, call and codec related lives in a shared Rust core, so both
platforms behave the same.

> **The app is meant for private Brew servers. Do not connect it to the
> TetraPack core directly.** The app speaks the same Brew protocol, but the
> operators of the TetraPack network do not want app logins there, and an
> account that transmits from the app may be blocked. Use a brew-server whose
> operator allows the app.

The original app was written by [ysamouhos](https://github.com/ysamouhos)
(up to 1.3.0). From 1.4.0 on it was rebuilt and extended in this fork by
[sebastianmadl](https://github.com/sebastianmadl) (OE4SXM). What changed in
each version is in [CHANGELOG.md](CHANGELOG.md).

## What it does

**Radio**
- Group calls with push-to-talk: on-screen button (hold or toggle), a
  headset key or the hardware PTT key of a PoC radio.
- Talkgroup list with scan. A scanned group is held after the call so PTT
  answers there.
- Emergency call (SOS) as on a real radio: hold the SOS button for two
  seconds (0.5 to 5, as set) and the radio transmits without a break, at the emergency priority
  (15, or 12–14 if you choose so), until SOS is held for two seconds again.
  It goes to the selected group or to an SOS talkgroup of your choice. A red
  alarm bar shows it on every tab. All of it is set under **Settings > SOS**.
  On a server with the `emergency-clear` extension a dispatcher can end the
  SOS when the user cannot; the app says so and stops transmitting.
- Call priorities and pre-emption.
- Who is talking: the callsign from the RadioID.net list, with the name
  (from your contacts or sent by the radio) and the ISSI small below it,
  and the last talkers on the radio screen.
- PTT refused while someone else talks: the status card shows that
  station's callsign big for three seconds.

**Calls**
- Private calls, full or half duplex, ringing or direct.
- An incoming call rings like a phone call: the system call screen on iOS, a
  full-screen call on Android.
- Phone-style keypad, call log, and speed dial for favourites (`*1`).
- Phone calls through the server's SIP gateway.

**Messages and location**
- Text messages (SDS) to radios and groups with delivery reports and flash
  messages, kept across restarts, with a tone, a notification and unread
  counters. When writing you choose subscriber (ISSI) or group (GSSI); in a
  group chat every message shows who sent it.
- Status messages (pre-coded status) on a server with `status-msg`: the
  server sends its list (names and colours). Your own status sits after
  the profile name under your callsign on the radio screen; a tap opens
  the list and sends it to the dispatcher (the server's first dispatch
  address), or to another ISSI or group. The flag in Messages and in every
  conversation sends one there. A status shows in the conversation as a
  coloured chip with its answer (sent, accepted, not reachable, refused);
  a received one also shows big over the group card for five seconds
  (from the server's dispatcher with "Dispatch" as the sender; a status the
  dispatcher sends to your ISSI also becomes your own status), and
  a call back request stays on the radio screen with a Call button.
- LIP location reports, sent and received, also in the background, with a
  status line (last fix, last report). PoC radios use the device's own GPS.

**Contacts**
- Own contacts with favourites; one search across your contacts and the
  RadioID.net callsign list, with a call and a message button on every row.

**Made for daily use**
- Several connection profiles (servers and ISSIs), switched with one tap.
- Runs in the background: calls come in with the screen locked. On iOS a Live
  Activity shows group and talker on the Lock Screen (callsign, name small
  below it) and in the Dynamic Island.
- Audio tuned for radio: automatic transmit level, noise suppression, receive
  level control.
- Connection quality at a glance: four bars next to "Online", like the
  signal bars of a radio. A poor connection is named on the radio screen
  ("Weak internet connection"), so missing audio has an explanation. A tap
  on the bars opens the figures: the ping of the last minute as a graph
  with a scale, how much it varies, reconnects, and how the received
  speech arrived (late, drop-outs).
- Light and dark, German and English.
- Android keeps itself up to date: a reminder when a new release is out,
  and one tap installs the file that fits the device (phone or PoC radio
  version).

### On Android and PoC radios

<p align="center">
  <img src="docs/screenshots/08-android-radio.png" width="24%" alt="Radio screen on Android">
  <img src="docs/screenshots/27-android-radio-small.png" width="24%" alt="Radio screen on the small display of a PoC radio">
  <img src="docs/screenshots/62-android-keypad-speed-dial-small.png" width="24%" alt="Keypad with speed dial on a PoC radio">
</p>

On a PoC radio the app uses the hardware PTT key, the channel knob (it
announces the chosen group) and the status LED, and the layout fits the small
display. The Hytera P60 works without teaching keys, and a speaker
microphone plugged into it is used for transmitting. Its orange key on top is
the SOS key (hold for two seconds); on other radios any key can be taught as
the SOS key under **Settings > Keys and accessories**.

The pictures are rendered from the app's code with sample data
(`flutter test test_screenshots --update-goldens`).

## Status

| Feature | Status |
|---|---|
| Brew connection: HTTP Digest discovery, session path, WebSocket `brew` sub-protocol, `X-Brew-Mode: Terminal`, Brew v1 | ✅ live-tested |
| Register / re-register / deregister, affiliate / de-affiliate talkgroups | ✅ live-tested |
| Group calls, half duplex PTT, talker name (SS-TPI mnemonic) | ✅ live-tested |
| Private calls, full duplex, hook (ring + answer) | ✅ live-tested |
| Private calls, half duplex, direct (no answer) | ✅ live-tested |
| Call priority 0–15, emergency (15), pre-emption | ✅ live-tested |
| Text SDS, private and group, SDS-TL delivery reports, flash messages | ✅ live-tested |
| LIP short location reports via SDS (send and receive) | ✅ live-tested |
| TETRA ACELP voice (ETSI EN 300 395-2), STE framing | ✅ live-tested |
| Talkgroup list with scan, DTMF in private calls | ✅ in app |
| Savox BTH-101 Bluetooth PTT headset (Android: SPP PTT, SCO audio, volume) | ✅ live-tested |
| Connection profiles (several servers / ISSIs), passwords in the keychain | ✅ in app |
| Contacts with search across the RadioID.net list, favourites and speed dial (`*1` on the keypad), call log | ✅ in app |
| Server extensions when offered: `mni` (Multi Network), `group-access`, `emergency-clear` (a dispatcher ends an SOS), `status-msg` (pre-coded status) | ✅ in app |
| Radio screen with scan hold, level meter, last talkers, refused PTT in the status card | ✅ in app |
| Voice codec fix (bit-exact ACELP encoder) and audio chain around the codec, see [below](#voice-codec-and-audio-chain) | ✅ in app |
| iOS: Live Activity, Dynamic Island, widget, background audio, own microphone capture | ✅ in app |
| PoC radios (Hytera P60): hardware PTT key, channel knob, status LED, speaker microphone | ✅ in app |
| Incoming private calls ring like a phone call (iOS CallKit, Android call notification), ring tone choice | ✅ checked on a device |
| Messages: new-message search, tone and notification, unread counters, kept across restarts | ✅ checked on a device |
| Group SDS: ISSI / GSSI choice when writing, sender per message in group chats, message button in the group menu and the group list | ✅ in app |
| German and English | ✅ in app |
| Android update reminder: newest GitHub release, matching APK (phone universal / arm64 / arm32 or PoC), checksum, system installer | ✅ in app |
| Connection quality: bars in the status pill, warning on the radio screen, sheet with ping graph, ping variation, reconnects, late speech and drop-outs | ✅ in app |

"Live-tested" means two instances of the client exchanged it through a real
brew-server, with Digest auth on (8/8 scenarios, no
server warnings).

## Voice codec and audio chain

What differs from the original app (up to 1.3.0), in the order the audio
takes.

### The codec itself

The voice codec is the ETSI TETRA ACELP reference code (EN 300 395-2),
vendored in `tetra_core/third_party/tetra-codec`, the same code brew-server
uses. Two functions of it were changed, nothing else:

- **`L_add` and `L_sub`** (`source/tetra-codec-impl.c`) add and subtract in
  unsigned 32 bit instead of signed. The reference code adds in signed
  32 bit and tests for the overflow afterwards. Signed overflow is undefined
  in C, so clang at `-O2` (Xcode, Android NDK) removed the saturation. The
  encoder then produced a bitstream that differs from the reference, and a
  radio played it as short full-scale bursts around 2.7 kHz (the "chirp" on
  transmit). The result of the two functions is the same as in the
  reference.
- The codec is built with **`-fwrapv`** (`tetra_core/build.rs`) as a second
  guard for the rest of the reference code.
- A test (`encoder_is_bit_exact_with_the_reference_build` in
  `tetra_core/src/codec.rs`) encodes a fixed signal and compares the
  bitstream with the one of the reference built with gcc `-O0`.

The decoder and the 60 ms STE framing are unchanged.

### Before the encoder (transmit)

| Step | Original | Now |
|---|---|---|
| Microphone | `record` plugin at 16 kHz, decimated to 8 kHz | the same on Android; on iOS an own capture (`app/packages/tetra_mic`) whose converter is rebuilt when the audio hardware changes mid-recording |
| High-pass | none | 4th-order Butterworth at 300 Hz, the lower edge of TETRA speech |
| Noise suppression | none | speexdsp preprocessor in the Rust core (`tetra_core/src/denoise.rs`), denoiser only, switchable, off by default (on in the PoC radio preset) |
| Level | fixed gain and a look-ahead limiter | automatic level control to about -24 dBov that only follows speech, with the gain setting as a trim; a manual mode uses the gain alone. The limiter stays |
| Pacing | one frame every 60 ms as soon as it is encoded | frames are held before sending starts and after an underrun (240 ms by default, 180 ms to about 1 s), and queued frames are dropped when the call ends |

speexdsp is vendored unmodified in `tetra_core/third_party/speexdsp`
(BSD licence).

### After the decoder (receive)

| Step | Original | Now |
|---|---|---|
| Level | none | level control to a target (-21 dBov by default) with 30 ms look-ahead, a maximum level and an optional boost |
| Sample rate | 8 kHz handed to the system | on iOS converted to 48 kHz in the app (polyphase windowed-sinc, cut-off 3.4 kHz) |
| Output | call volume | media volume for group calls and PTT; the voice-call mode only in full-duplex calls. Loudspeaker / earpiece switch on the Radio tab and on the call screen. On Android the earpiece plays as voice-call audio through a vendored `flutter_pcm_sound` (`app/packages/flutter_pcm_sound`), since Android never routes media audio to the earpiece. Full-duplex calls play through the echo canceller's own path: on iOS through the microphone's voice-processing engine (`app/packages/tetra_mic`), on Android as a voice call with the voice-call microphone source |

"Record my transmissions" under Settings > Audio saves the microphone signal
and the encoder input as WAV, to check the chain.

## Layout

```
tetra_core/      Rust: everything protocol, call and codec related (shared by both platforms)
  src/protocol.rs   Brew wire format (mirrors brew-server's protocol.rs byte for byte)
  src/calls.rs      Call engine: group/private, simplex/duplex, priority, pre-emption, timers
  src/sds.rs        SDS-TL text (Latin-1, ISO 8859-7 Greek, UCS-2), reports, LIP encode/decode
  src/codec.rs      ACELP encoder/decoder + 60 ms framing (vendored ETSI codec, same as server)
  src/transport.rs  Digest auth, discovery, TLS (rustls + ring), WebSocket upgrade
  src/client.rs     The running terminal: reconnect, re-registration, SDS bookkeeping, audio
  src/control.rs    Basestation control channel (hidden in the app)
  src/denoise.rs    Transmit noise suppression (speexdsp)
  src/api.rs        Flat API for flutter_rust_bridge
  tests/            Unit tests + end-to-end test against a mock Brew server
  examples/live_two_terminals.rs   Live test against a real brew-server
app/             Flutter UI (Radio, Calls, Messages, Contacts, Settings)
  lib/model/        TerminalModel, settings, contacts
  lib/screens/      One file per tab, connection form, settings pages
  lib/services/     Audio in/out, level control, call alerts, location
  lib/ui/           Shared widgets, theme, German texts (l10n_de.dart)
  tool/             setup.sh, Android variant switch, iOS ring tones
  ios_widgets/      Live Activity and widget extension
  packages/
    headset_ptt/    Android: Bluetooth headset PTT over SPP, SCO routing
    poc_ptt/        Android: PoC radio PTT key, knob, LED, background key service
    tetra_call/     Incoming call ringing (CallKit / Android), message alerts
    tetra_live/     Live Activity (iOS), status notification and service (Android)
    tetra_mic/      iOS microphone capture
    app_update/     Android: build info, install permission, hands an update to the installer
```

All TETRA logic lives in Rust, so Android and iOS behave identically. The
Flutter side only moves 8 kHz PCM between the mic/speaker and the core.

## Build (Android)

Prerequisites: Flutter ≥ 3.22, Android Studio with the NDK, Rust via rustup.

```bash
cd app
./tool/setup.sh        # one time: platform folders, Rust bridge, permissions, bindings
flutter run            # with an Android phone attached
```

### Download

Finished builds are on the
[Releases page](https://github.com/sebastianmadl/TetraTerminal/releases),
with a note on which file is for which device. The iPhone build is unsigned
and has to be sideloaded.

On Android the app keeps itself up to date: it reminds you of a new release
and installs the file that fits the installed one (phone or PoC radio
version, same CPU type), checked against the release's checksums. Settings >
App update checks by hand or turns the reminder off. A build that came from
the Actions page updates the same way once a newer release is out.

### Builds from GitHub Actions (no Mac needed)

`.github/workflows/testflight.yml` (started by hand, or by a version tag)
signs the iOS app and uploads it to TestFlight. It needs the App Store
Connect API key and the team ID as repository secrets, listed at the top of
the file.

`.github/workflows/android.yml` and `ios.yml` build the app on every push to
`main`, or by hand from the Actions tab for any branch. The files download as
they are:

| File | For |
|---|---|
| `TetraTerminal-<version>.apk` | Android phones (all CPU types) |
| `TetraTerminal-<version>-arm64.apk`, `-arm32.apk` | the same, smaller, one CPU type each |
| `TetraTerminal-<version>-poc.apk` | PoC radios (with the background key service for the PTT key) |
| `TetraTerminal-<version>.ipa` | iPhone: install with Sideloadly or AltStore, signed with a free Apple ID (re-sign every 7 days) or your own certificate |
| `TetraTerminal-simulator` | `Runner.app` for the iOS Simulator |

The normal APKs leave out the Accessibility key service, because Google Play
Protect blocks sideloaded apps that declare one. Use the `-poc` file only on
PoC radios.

Android test builds are signed with a fixed key when the repository has the
secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`,
`ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`; then each build installs over
the previous one. Without them every run signs with its own debug key and
Android refuses the update. `release.yml` builds both platforms, tags the
commit and publishes a GitHub Release.

### First run

Choose the language, then tap the connection pill at the top and add a
connection: server URL (e.g. `https://your-host:9000/brew/`), the username and
password from `[auth.users]` in `brew-server.toml`, your ISSI and your call.
Add talkgroups (GSSIs) under **Contacts > Groups**.

Do not enter the TetraPack core as the server (see the note at the top).

## Tests

```bash
cd tetra_core
cargo test                                   # unit tests + end-to-end session against a mock server

# against a running brew-server with two [auth.users] entries:
cargo run --example live_two_terminals -- http://127.0.0.1:9100/brew/ 2040001:pw1 2040002:pw2 91

cd ../app
flutter analyze --no-fatal-infos
flutter test                                 # app logic and widgets
flutter test test_screenshots --update-goldens   # renders the screens to PNG
```

## Protocol notes

* **Spec sources**: TetraPack Brew specification; brew-server `src/protocol.rs`
  as ground truth for layouts (v1 `mnemonic[34]` on `GROUP_TX` and
  `SETUP_REQUEST` only, 2-byte `CONNECT_CONFIRM`, 58-byte `SHORT_TRANSFER`,
  36-byte STE voice payload carrying two 137-bit ACELP subframes).
* **Private calls** follow FlowStation semantics as documented in
  brew-server: `SETUP_REQUEST` → `SETUP_ACCEPT` + `CALL_ALERT` →
  `CONNECT_REQUEST` (answer) → `CONNECT_CONFIRM`. `method=1` rings,
  `method=0` connects directly. `duplex=1` keeps both microphones live.
* **Half-duplex private floor**: the talker sends `SIMPLEX_GRANTED` on PTT
  and `SIMPLEX_IDLE` on release; the other side treats a received
  `SIMPLEX_GRANTED` as "peer talking".
* **Priority**: ETSI 4-bit call priority. 12–14 are pre-emptive, 15 is
  emergency. Higher number wins (brew-server's `higher_priority_number_wins`).
  SOS sends its `CALL_GROUP_TX` at the chosen priority (15 by default) and
  asks for the floor again whenever it is lost; nothing else is sent, so it
  works with every Brew server.
  When the server offers `emergency-clear` in `X-Brew-Extensions`, the app
  takes the offer after `SUB_REGISTER` with an empty
  `SERVICE_EMERGENCY_CLEAR` (0x2A, `{}`). A dispatcher can then end the SOS:
  the server sends `{"issi":N,"by":"…"}`, the app switches SOS off, says so
  in the status card and answers `{"issi":N,"cleared":true}` (`false` when no
  SOS was on). SOS can be started again by hand right away. Without the
  offer (TetraPack, older servers) nothing changes.
  The server pre-empts group floors; the client also pre-empts its own
  lower-priority private call for a pre-emptive incoming call, and picks
  which call's audio to play by priority.
* **SDS**: text uses PID 0x82 (0x89 for flash) with SDS-TL; reports are
  requested for private messages only. A group SDS is an ordinary SDS whose
  destination is the GSSI: brew-server passes it to every connection with
  that group affiliated. Radios on a FlowStation get it only when the station
  and the server use the `group-sds` extension. LIP uses PID 0x0A short location
  reports (76 bits), validated against the live Athens beacon in
  brew-server's tests.
* **Pre-coded status**: a status is a 16 bit number (ETSI TS 100 392-2
  V3.10.1 clause 14.8.34) and travels over Brew as a 16 bit SDS. When the
  server offers `status-msg` (docs/Brew-Extensions.md 12l in brew-server),
  the app takes the offer after `SUB_REGISTER` with an empty
  `SERVICE_STATUS_MSG` (0x2D, `{}`). The server answers with its list
  (`SERVICE_STATUS_LIST`, 0x2E: values 0x8000 to 0xEFFF with name and
  colour, and the dispatch addresses) and again on every change; the app
  keeps the last list per connection profile and offers "Set status" only
  after a list came on the current connection. A status in either
  direction is `SERVICE_STATUS_MSG` `{"uuid","status","acked"}` right before
  the `SHORT_TRANSFER` and the 16 bit `SDS_TRANSFER` with the same uuid, so
  the radio's base station sends D-STATUS. The network's answer is a status
  from the called address (0xFE00 accepted, 0xFE05 not reachable, other
  0xFE01 to 0xFE1F refused; TCCA TTR 001-01 V7.0.0 clause 11.2): the app
  matches it to the newest status it sent to that address within 30 s.
  0xFEFF / 0xFEFC are call back requests. A status the dispatcher assigns
  from the server's dashboard (`"assign":true` in the message since
  brew-server 26.12.40 / public 1.22.39; on an older server one from the
  server's sender address, the last of the dispatch addresses) with a
  value of 0x8000 to 0xEFFF becomes the app's own status, to its ISSI and
  to a group. The app answers a status itself
  only when "Acknowledge statuses" is on (the default), never an answer
  and never one marked `acked`. Without the offer (TetraPack, older
  servers) nothing is sent and a 16 bit SDS stays what it was.
* **Connection quality** needs nothing from the server and no Brew message:
  the client sends a WebSocket Ping (RFC 6455, 5.5.2) on the Brew connection
  every 10 s, every 2 s while voice runs or the figures are shown, and
  takes the round trip from the Pong that every WebSocket stack returns.
  The bars come from the pings alone: the usual round trip (below 125 ms
  very good, below 250 ms good, below 500 ms fair) and how much the pings
  differ from one to the next (below 40 / 100 / 200 ms); the worse of the
  two counts, and a ping without an answer within 5 s means poor. Brew runs
  over TCP and the pings share the connection with the voice, so whatever
  holds up voice on this side shows in them. The spacing of the received
  traffic frames (one per 60 ms; "late" is more than 120 ms behind, a
  drop-out a gap of 300 ms and more inside one transmission) is shown as
  figures but does not move the bars, because it also depends on the
  talker's side (`tetra_core/src/quality.rs`,
  `app/lib/services/link_quality.dart`).

## Known gaps / next steps

* **Device tests open** for the newest features, see the notes in
  [CHANGELOG.md](CHANGELOG.md) (Back / Quit app on Android, Play Protect
  with the phone APK, contacts search and speed dial, the update reminder,
  the connection quality display and its thresholds).
  Calls and messages were checked on a device on 2026-11-27.
* **Android cannot bring the app to the front by itself** while the phone is
  unlocked and the app is in the background; a call shows as a heads-up
  notification there.
* **Half-duplex private floor against real radios**: verified client-to-client
  through brew-server. Whether a Basestation-attached radio uses the
  `SIMPLEX_GRANTED`/`SIMPLEX_IDLE` grant fields the same way is unverified.
* **ACELP codec licensing**: the vendored ETSI reference codec comes from the
  brew-server repo. Check ETSI's IPR terms before publishing to an app store.

## Credits

* [ysamouhos](https://github.com/ysamouhos): original app and Rust core,
  brew-server.
* [sebastianmadl](https://github.com/sebastianmadl) (OE4SXM): rebuild from
  1.4.0 on (interface, iOS, audio chain, PoC radios, calls, messages).
