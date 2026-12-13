# Changelog

Newest version on top. Versions up to 1.3.0 are the original app by
[ysamouhos](https://github.com/ysamouhos). From 1.4.0 on the app was rebuilt
and extended in this fork by [sebastianmadl](https://github.com/sebastianmadl)
(OE4SXM): new interface on both platforms, iOS as a full platform, the audio
chain, PoC radio support, phone-style calls and the messages rework.

Entries marked *(not yet verified on a device)* compile and pass the automated
tests but still wait for a test on real hardware.

## 1.9.22 (2026-12-13)

- Status card: the talkgroup name has the whole line. The group number
  sits at the end of the "Channel free" line and is hidden while receiving
  and sending. The Scan capsule no longer takes half of the line from the
  name. *(not yet verified on a device)*
- The Scan capsule always reads "Scan" and keeps its width: green while
  scan is on, grey while it is off.

## 1.9.21 (2026-12-13)

- Scan in the status card: with scan on and the channel free the "Scan"
  capsule is tinted green, so it shows at a glance that the radio is
  scanning. Off it stays grey ("Scan off"); while someone talks it stays
  white on the coloured card. The number of scanned groups is no longer
  shown there (it is in the group menu).
- Reconnecting: after a lost connection the app tries again after 1, 2,
  4 and 10 seconds, then every 30 seconds (the 10 second step is new).
  A connection that died silently, for example on a change of network, is
  now noticed: three pings in a row without an answer and the app drops
  it and connects anew, instead of showing "Online" with nothing coming
  in. Android: while the connection is lost the app keeps the device
  awake (for ten minutes at most), so it also reconnects with the screen
  locked. *(not yet verified on a device)*

## 1.9.20 (2026-12-12)

- Group call left open at the server: when another radio keyed up on the
  talkgroup while the app was transmitting, the app dropped its own
  transmission, showed "pre-empted by a higher priority call" and never
  sent the call end (`GROUP_IDLE`) for it, so the server kept the call as
  "talking" for 60 seconds (server log of 2026-12-12, two of twelve
  calls). Now the priority decides: against a talker of the same or a
  lower priority the app keeps transmitting until PTT is let go and ends
  its call with its own `GROUP_IDLE`; the other talker is heard afterwards
  if still on air. A talker of a higher priority takes the floor: the app
  gives way and sends the `GROUP_IDLE` for its call first. The server
  ending the app's call is followed as before.
  *(not yet verified on a device)*
- Disconnecting while transmitting or in a private call: the transmission
  and the call are ended before the app deregisters.

## 1.9.19 (2026-12-12)

- Replay: Settings › Audio › Replay keeps the last 1 to 10 group
  transmissions you heard (off by default). The oldest is replaced by the
  next one. On the radio screen "Replay" next to "Last talkers" opens the
  list; a tap plays a transmission again, a second tap stops it. Live
  audio and PTT always go first and stop a replay; while a call is heard a
  replay is refused. Kept in memory only, never written to storage, up to
  3 minutes per transmission. Recording costs no CPU work: the decoded
  frames are kept as they are, and with replay off nothing is kept.
  Private calls and your own transmissions are not kept.
  *(not yet verified on a device)*
- Very small screens (2.4" PoC radios such as the Hiroyasu, about
  240 x 320): the keypad no longer runs under the navigation bar. On such
  a screen its layout follows the room there is: flat keys a third of the
  screen wide share the height that is left, TETRA / Phone is one button
  beside the number, the call options are the icon next to it. The PTT
  button on the radio screen shrinks to fit between loudspeaker and SOS,
  and the status card keeps the group name readable. Phones and the larger
  PoC radios look as before. *(not yet verified on a device)*

## 1.9.18 (2026-12-12)

- Hytera PDC680: implementation finished. The big PTT key, microphone, knob
  and status LED and the SOS key are now set up together as one complete
  radio profile.

## 1.9.17 (2026-12-10)

- Hytera PDC680 SOS key: a long press on the radio switches SOS on, and
  off again, at once. DK7TD's log shows why the key did nothing: the radio
  holds the key back until it is let go and then reports press, long press
  and release within 40 ms, so the app's hold time could never run out
  (the hold bar only flashed). The app now takes the radio's long press,
  from the call app and from the key event alike, once; a short press does
  nothing. How long the key must be held is the radio's setting, the app's
  SOS hold time does not apply to this key. Settings › SOS says so.
  *(not yet verified on a device)*
- Hytera PDC680 knob: pressing the knob back to volume on the radio works
  again whatever key 300 was set to. While the app's own knob mode was
  "talkgroups" (key 300, or "Knob changes talkgroups" on), it also took the
  volume keys the radio sends in its volume mode, so the knob kept changing
  talkgroups (DK7TD on 1.9.16; the same since 1.9.13). A click in the
  radio's channel mode now puts the app's knob mode on volume.
  *(not yet verified on a device)*
- "Last key seen" (Keys and accessories) shows the last four keys and key
  reports, newest first, one per line, each with how long before the newest
  it came, and a long press as "long". One entry could not tell a press and
  release from a release alone.
- Hytera DMR radios: the status LED flashes exactly as long as set. The
  100 ms minimum of 1.9.13 is gone: DK7TD saw the 50, 100, 200 and 400 ms
  flashes of the LED test page, also with the screen locked.
- 1.9.13 on the PDC680, confirmed by DK7TD: green flash every 2 s, red
  while transmitting and off right after, also locked; key 300 switches the
  knob with one or two beeps; the camera key is free again.

## 1.9.16 (2026-12-10)

- Scan priorities: every talkgroup has a scan priority, High, Normal
  (default) or Low, set in the talkgroup's edit form (Contacts > Groups or
  "Edit groups"). Among group calls of the same call priority, a call on a
  group with a higher scan priority is heard first and takes over from a
  lower one; at the same level the call already heard stays. The selected
  group always counts as high, and emergency calls still come first. The
  group menu shows High / Low next to a group. Asked for by Sebastian.

## 1.9.15 (2026-12-10)

- Android: the action menus (for example tapping a contact) scroll and may
  grow to the full screen height. On a small PoC screen the menu was capped
  at about half the height, so the last entries, Edit and Delete of a
  contact, were cut off and could not be reached. Normal phones with a large
  font were affected too. iOS was not. Found by Sebastian on the P60.
- Talkgroup menu (tap the status card): when the whole list does not fit
  under the card, the menu moves up as far as it needs to, up to the top
  of the screen, and uses all the room down to the tab bar before the list
  scrolls. On a PoC radio it showed only about three groups. Asked for by
  Sebastian (P60).

## 1.9.14 (2026-12-10)

- Late entry when changing the talkgroup: switching to a group whose call
  is already running now joins that call and plays the rest of the over.
  The server often counts the connection into the call before the switch
  (routing without affiliation, a talkgroup pool, or the connection was
  still in the call from before it left the group) and then sends no new
  call header; the app used to throw the first header away because it was
  not on the group yet, so the over stayed silent until the next one. The
  app now keeps the header of a call on a group it is not on and uses it
  when it joins that group. Only reconnecting used to help. Found by
  Sebastian on TetraPack 26200 through a talkgroup pool.

## 1.9.13 (2026-12-10)

- Hytera PDC680: the key above the PTT (300) switches the knob between
  volume and talkgroups at any time, with one beep for volume and two for
  talkgroups. "Knob changes talkgroups" now only sets the mode the knob
  starts in. The key below the PTT (301) is no longer used and keeps its
  camera; key 300 is no longer a PTT, since the big PTT works through the
  call app. Asked for by DK7TD.
- Hytera PDC680: while the call app hands the big PTT to the app, it also
  takes the top key (the orange SOS key) and the knob's channel keys
  (after the knob is pressed into channel mode) from the radio and reports
  them through its third-party interface. The SOS key now works from
  there too (status 1 down, 2 held, 0 / 3 released, as in Hytera's own
  client library), and the knob in channel mode changes the talkgroup
  (up = next). Read from the call app; *(not yet verified on a device)*
- Hytera PDC680 status LED: a new LED pattern is sent only after the old
  one is switched off. Sent on top of a running one, the radio kept the
  old one: red stayed for about a minute after transmitting and the green
  idle flash never showed (DK7TD). Blinking now runs without end (cycle 0,
  as Hytera's call app and the system vibrator use it), so it needs no
  refresh and keeps going while the radio sleeps; flashes last at least
  100 ms there. *(not yet verified on a device)*
- LED test page: green flashes of 50, 100, 200 and 400 ms every 2 s for
  the PDC680, to find which flash lengths its LED shows.

## 1.9.12 (2026-12-10)

- Hytera PDC680 big PTT: the call app (`com.dream.call` 2.5.05) counts a
  PoC app as a running third party only when its listener is registered
  with type 1; 1.9.10 and 1.9.11 sent 0, so the call app kept the key
  with the radio whatever the radio settings said. The app now registers
  with type 1, stops the call app's ping check (`setCallLibVersionInfo`)
  and checks every 30 s that it is still registered (another PoC app can
  unregister it). Confirmed on DK7TD's PDC680 with "Third party first";
  the microphone works on it too (the call app releases it once told
  about the transmission, since 1.9.11).
- Hytera PDC680: Settings > Keys and accessories has a "Big PTT" row
  that shows who the call app gives the key to (the app or the radio),
  and the device row names both radio settings it needs: "Priority" on
  and "Third party first". If the radio takes the key back while it is
  held, the app stops transmitting.
- Hytera PDC680 microphone: new microphone test page (Settings > Keys and
  accessories). "Run all" records 1.5 s with every Android audio source
  in normal and in call mode, plus the plain microphone while the call
  app is told about a PoC call and after the audio path was handed to
  Android, and lists the level, the microphone used and whether Android
  silenced the recording. The "Microphone inputs" line also shows the
  radio's recording policy, its call type, and what Android said about
  the recording at the last transmission.
- Hytera PDC680: what the radio's software says about the microphone,
  read from its system services: recordings can be blocked by device
  policy (`persist.sys.dream.record_enable`); `poc_status` is unknown to
  the PDC680 (it only works on the P60); and the audio service hands the
  audio path to Android only for "roip" calls, not for the "poc" call
  type that 1.9.11 reports.

## 1.9.11 (2026-12-09)

- Knob switch beeps (PDC680): the second of two beeps was hard to make
  out (DK7TD). `TONE_PROP_BEEP` only sounds for about 35 ms whatever
  duration is asked for; the beeps are now a steady tone of 150 ms, one
  every 400 ms. *(not yet verified on a device)*
- Hytera PDC680 status LED: DK7TD read the colour values off the LED
  test page: 1 red, 2 green, 3 orange, 4 to 7 dark. That matches what
  the app uses for transmit, receive and notices.
- Hytera PDC680 microphone: still silent with 1.9.10 (DK7TD). The
  radio's audio service picks the audio path from
  `sys.drm.prop.current.call.type`, which the call app sets to "poc"
  only while it knows a PoC call runs. The app now reports its
  transmissions to the call app (`setVoipState`) while the microphone is
  open. *(not yet verified on a device)*
- Hytera PDC680 big PTT: still not reaching the app with 1.9.10 and the
  radio set to "Third party first" (DK7TD). Being looked into with the
  call app's log.

## 1.9.10 (2026-12-09)

- Hytera PDC680: the big PTT key now works. It belongs to the radio's
  call app (`com.dream.call`), which hands it to a PoC app only through
  its third-party interface. With the PDC680 profile the app now
  registers there like a PoC app (bind `3RD_PARTY_CALL_MANAGER_SERVICE`,
  `getPocCallApiEx` + `addDreamCallSrvListener`, `setRegisterStatus`),
  answers the call app's ping, and takes the key from
  `IPocCallSrvListener.onPtt` and the `ptt_status` system setting. The
  radio must be set to hand the key over: Radio app (German "Funkgerät") > Settings >
  Basic settings > Priority on, then "Third party first". Interface read from the call
  app 2.5.05 of DK7TD's radio; not public API. Native:
  `HyteraCallApi.kt`, Dart: `PocProfile.callApi`.
  *(not yet verified on a device)*
- Hytera PDC680: no audio went out and the level bar stayed empty (DK7TD).
  The radio's audio driver gives the microphone to an app only in the
  PoC audio mode (`poc_status`, as on the P60), and the app only set it
  for model names starting with HYT-P / PNC460 / PNC560. The PDC680
  profile now sets it whatever the model name (`PocProfile.pocAudio`).
  *(not yet verified on a device)*
- Hytera PDC680, knob switch (1.9.9): DK7TD could not understand the
  spoken "Lautstärke" / "Gruppe": his radio speaks with a Chinese voice.
  Now the switch beeps instead, once for volume and twice for
  talkgroups (Settings > Keys and accessories > "Beep instead of
  speech", on by default, shown while the knob changes talkgroups).
  With speech chosen, the words and the talkgroup names are spoken in
  the app's language, and where the engine has no voice for it in
  English. The switch also says to take the camera off the key below
  the PTT in the radio's system settings: the radio opens the camera
  even while the app uses the key. *(not yet verified on a device)*
- Hytera PDC680 status LED: the LED there belongs to the radio's DSP,
  not to the PoC firmware the P60 has. Its firmware added
  `setLedNotifyWithLedindex` / `turnOff` to the notification service,
  which hands colour, on/off times and a cycle count to the DSP
  (`CommonManager.sendControlLed`, read from the radio's framework.jar
  and services.jar). The app now uses it where the radio's DSP service
  exists: transmit colour 1, receive colour 2 (the values the radio's
  own apps use, read as red and green), notice colour 3 (guess for
  orange). The DSP makes the blink rhythm itself, so it should stay even
  with the screen locked. The LED test page has a new section that
  lights colour values 1 to 7 one by one to find out the real colours.
  *(not yet verified on a device)*
- Talker names sent in the 7-bit alphabet (real radios, e.g. via an
  eBTS) are now decoded as the GSM default alphabet (3GPP TS 23.038), as
  the TETRA 7-bit text coding names it, instead of ASCII: DO9BB showed
  as "H^ls" because 0x5E is "Ü" there. Same for 7-bit SDS texts, with
  the escape table (€, [, ], {, }, ...). Names already in the call log
  stay as they were stored.

## 1.9.9 (2026-12-09)

- Hytera PDC680: while "Knob changes talkgroups" is on, a tap on the key
  below the PTT (code 301, the camera key by default) switches the knob to
  volume, the next tap back to talkgroups. The app announces "Volume" /
  "Talkgroup" (German "Lautstärke" / "Gruppe") and ticks. In volume mode
  the knob keys (24/25) pass through to Android, which sets the volume as
  without the app. The key no longer opens the camera while the app uses
  it. Idea by DK7TD. Native: `PocPttHub.knobToggleKey` / `knobVolume`,
  event `knobMode`; Dart: `PocPttKnobMode`, `PocProfile.knobToggleKey`.
  *(not yet verified on a device)*

## 1.9.8 (2026-12-09)

- PoC radios: new device profile "Hytera PDC680" (Settings > Keys and
  accessories > Device). Thanks to DK7TD for reading out the key codes
  on his radio. The
  big PTT key belongs to the radio's built-in DMR app, so the small key
  above it (code 300) is the PTT; SOS key 305. The knob sends the volume
  keys (24 clockwise = next group, 25 = previous); it keeps setting the
  volume unless "Knob changes talkgroups" is switched on. Profiles other
  than the P60 now pass their key codes to the plugin
  (`Settings.pocKeys`). *(not yet verified on a device; the status LED
  does not work on the PDC680 so far)*

- Small screens: on a Hytera PDC680 with a large system font the tab
  labels wrapped ("Nachrichte/n"), pushed their icons up, and "Gruppen
  bearbeiten" in the group menu broke over two lines and was cut off.
  Now the font scale is limited to 1.1 on screens narrower than 360
  logical pixels (`ScreenFit`, applied to every route, dialogs and sheets
  included); the tab labels ignore the system font size because they are
  already sized to the width of a tab; the two buttons at the foot of the
  group menu shrink to fit one line. Phones keep the full system font
  size. *(not yet verified on a device)*

## 1.9.7 (2026-12-09)

- PoC radios, status LED: the idle flash now copies a Motorola MTP6650,
  measured frame by frame from a video of one: a green flash every 2.0 s,
  lit in two frames at 30 fps; the app flashes for 50 ms. That is the new default;
  "Idle flash" offers 2 s (MTP6650), 3, 5, 10 and 30 s instead of the free
  number field of 1.9.6. A stored value snaps to the nearest choice.
  *(not yet verified on a device; the rhythm still drifts with the screen
  locked, see the LED test below)*
- Connection sheet (tap the connection pill): new first row "Connected
  for", counting up every second since the current connection came up
  ("42 s", "5 min 03 s", "2 h 07 min"); "–" while not connected.
- Settings, About: the developers are listed sebastianmadl (OE4SXM) first,
  then ysamouhos with "up to version 1.3.0", the version of the original
  app he wrote.
- PoC radios: new "LED test" page under Settings > Keys and accessories
  (with "Status LED" on). It switches the firmware's own LED patterns
  (Hytera `setLedFlashingMode` ids 1 to 27, firmware names shown) one at a
  time while the app leaves the LED alone. Reason: with the screen locked
  the app's own blinking of 1.9.5 / 1.9.6 loses its rhythm (Android stops
  the app's timers while the processor sleeps; seen on the P60). A pattern
  the firmware blinks by itself does not have that problem, so the test
  shows which ones exist and what they look like. The blink codes
  themselves are unchanged in this version.
  *(not yet verified on a device)*

## 1.9.6 (2026-12-08)

- PoC radios, status LED: the interval of the green idle flash is a number
  field now instead of the choice 3 / 5 / 10 s (Settings > Keys and
  accessories > "Idle flash every (seconds)"): 0.2 to 30 seconds in steps
  of 0.1, typed with a point or a comma (1.5, 1,5, ,5). The default is 2 s
  instead of 10 s, which is about what a Motorola MTP6650 does (1.5 to 2 s,
  measured on one). An interval set in 1.9.5 is kept. The flash itself
  stays 0.1 s. *(not yet verified on a device)*

## 1.9.5 (2026-12-08)

- PoC radios with a status LED (Hytera firmware, P60): the LED follows the
  blink codes of a TETRA hand-held (Motorola MTP6650 Feature User Guide,
  appendix A, table 29), with "Use hardware PTT and knob" on:

  | LED | Meaning |
  | --- | --- |
  | green, 0.1 s flash every 10 s | online, idle |
  | green, steady | in use: a group or private call is heard |
  | red, steady | transmitting (kept from before; the guide shows green) |
  | red, blinking 0.5 s / 0.5 s | connecting to the server |
  | red, steady | out of service: no connection |
  | orange, blinking 0.25 s / 0.25 s | an incoming private call rings |
  | orange, steady | PTT refused (3 s), a status from the dispatcher (5 s), the app starting (2 s) |
  | off | disconnected by the user |

  The guide gives no times, so these are the app's own. New under
  Settings > Keys and accessories: "Status LED" (on by default) and the
  interval of the idle flash (3, 5 or 10 s). The firmware only has steady
  patterns, so the plugin makes the rhythm itself, also with the screen
  off. Charging is still shown by the radio itself. Before, the LED only
  showed transmit and receive.
  *(not yet verified on a device: the orange pattern, the flash with the
  screen locked, and how it mixes with the charging light)*

## 1.9.4 (2026-12-08)

- "Tones over the media channel" (Settings > Calls and background >
  Messages, off by default). Off, as before: the message tone and the tone
  of an assigned status are notification sounds, silent in silent mode and
  at notification volume. On: the app plays them itself like the radio
  audio, at media volume and also in silent mode; the message tone is then
  the app's own (two notes, `message_tone.wav`), and the notification that
  shows while the app is not on screen stays quiet (Android: category
  "Messages (tone over media)"). Android and PoC radios: the ring tone of
  an incoming private call follows the switch while the app is on screen;
  the call notification in the background and the iPhone's call screen
  keep ringing through the system. iPhone: where the app cannot start the
  tone itself, the notification sound is used as before.
  *(not yet verified on a device)*

## 1.9.3 (2026-12-08)

- Changing the talkgroup by hand (list, knob) now ends the call heard on
  the device: its audio stops at once and the radio is on the new group.
  Before, the call that ran kept playing until it was over. With scanning
  the old group stays affiliated, so the conversation there is kept silent
  until that group has been quiet for 15 seconds, otherwise its next over
  would pull the radio straight back; after that it is scanned as usual.
  Going back to the group ends the silence at once. An emergency call
  (priority 15) is always heard. Without scanning the old group is left
  and its call is over for the app.
- A status the dispatcher sends from the server's dashboard to a group
  becomes the own status of every app in that group, like one sent to the
  app's ISSI since 1.9.1: the line under the callsign jumps to it, the LED
  and the vibration of 1.9.2 apply. brew-server 26.12.40 / public 1.22.39
  marks such a status with `"assign":true` in `SERVICE_STATUS_MSG` and
  books it for the apps in the group itself; the app follows the field.
  On an older server it takes a status from the server's sender address
  (the last of the dispatch addresses) as assigned. A status a radio or
  another app sends is only shown, also from a dispatch console's address
  (before, any dispatch address counted for a status to the app's ISSI).
  A group status is still never acknowledged.
- A status the dispatcher assigns plays its own tone (three rising notes,
  `status_assigned.wav`, made by `tool/make_ringtones.py`) instead of the
  message tone: while the app is on screen and as the sound of the
  notification otherwise. Android has a notification category "Assigned
  status" for it. Needs "Notify on new messages" on, like before.
  *(not yet verified on a device)*

## 1.9.2 (2026-12-07)

- A status the dispatcher assigns to the app (the one that becomes the own
  status since 1.9.1) is now hard to miss: on a Hytera PoC radio (P60) with
  "Radio buttons" on, the top LED shows the firmware's call hold pattern
  (LED id 18, the one HyTalk shows between two overs of a call: orange) for
  5 seconds, and the device vibrates. Transmit (red) and receive (green)
  win while a call runs. The tone is the message tone that every received
  status already plays when "Notify on new messages" is on (Android, PoC radios and
  iPhone; a notification with sound while the app is not on screen).
  *(LED colour not yet verified on a device)*

## 1.9.1 (2026-12-07)

- A status the dispatcher sends from the server (SDS Center > Status; its
  sender ISSI is one of the dispatch addresses of the status list) is named
  "Dispatch" wherever the sender shows: over the group card, in the
  conversation list and its title, in the notification and in the call back
  bar. A contact with that number keeps its own name. Before, it read
  "ISSI 9000".
- "Acknowledge statuses" is now on by default: a status sent to the app's
  ISSI is answered with 0xFE00, so the dispatcher sees "acknowledged" in
  the SDS Center. Still never for a group status, an answer or a status
  marked `acked`, and it can be switched off under Settings > Calls and
  background > Messages.
- A status the dispatcher sends to the app's ISSI from the server (source
  is one of the dispatch addresses, value 0x8000 to 0xEFFF) becomes the own
  status: the line under the callsign and the tick in "Set status" jump to
  it, and the sheet says who set it. It still shows as an incoming status
  as well. A status from a radio, one to a group and the reserved values
  (call back request, answers) do not change the own status. The server
  keeps showing as a device's status only what the device sent itself.
  *(not yet verified on a device)*

## 1.9.0 (2026-12-07)

- Status messages (pre-coded status, Brew extension `status-msg`,
  brew-server 26.12.29 / public 1.22.29 and newer, FlowStation 26.12.19 /
  public v0.7.5 for D-STATUS at the radio). Only when the server offers it;
  without the offer nothing changes.
  - Core: the offer is taken after `SUB_REGISTER` with `SERVICE_STATUS_MSG`
    `{}` (0x2D, again after every reconnect). `SERVICE_STATUS_LIST` (0x2E) is
    passed to the app. A `SERVICE_STATUS_MSG` names the 16 bit SDS of the same
    uuid that follows within 30 s as a status (only if the bits match).
    `send_status` sends message, `SHORT_TRANSFER` and the 16 bits (big
    endian) with one new uuid. Answers 0xFE00 to 0xFE1F are matched to the
    newest status sent to that address within 30 s; one nobody waits for is
    dropped.
  - The list comes from the server and is kept per connection profile, so
    old entries keep their names; "Set status" is offered only after a list
    came on the current connection and only when it is not empty.
  - Radio screen: the own status after the profile name under the callsign
    (dot in the status colour, name). A tap opens "Set status": the list
    with colours, the target (first dispatch address, or another dispatch
    address, a talkgroup or any ISSI), and the last status with its state.
  - Messages: a flag next to "New message" opens the same sheet, and a flag
    in every conversation sends a status to that peer. A status shows in the
    conversation as a coloured chip; a sent one with its state (sent,
    accepted, not reachable, refused).
  - A received status: in the sender's (or the group's) conversation,
    unread, with tone and notification like a message, and for five seconds
    big over the group card (sender, name, ISSI and value). A call back
    request (0xFEFF, urgent 0xFEFC) stays as a bar on the radio screen with
    a Call button (opens the keypad with the number) until called or
    dismissed. Unknown values show as hex (`0x9000`).
  - Settings > Calls and background > Messages: "Acknowledge statuses" (only shown on a
    server with `status-msg`, off by default) answers a status to us with
    0xFE00, never an answer and never a status marked `acked`.
  *(not yet verified on a device)*

## 1.8.2 (2026-12-06)

- Android: the update check runs every time the app starts (before: at most
  every 12 hours). Coming back from the background it still checks at most
  every 12 hours.
- Android: one notification instead of two. With the live notification on,
  the LIP position reports ride on its service (now also of type location)
  and the separate "Location (LIP)" notification is gone. With the live
  notification switched off, the location keeps its own notification, as
  Android needs one for location in the background.
  *(not yet verified on a device)*
- Android: in a question with one answer ("Disconnect from the server?")
  the answer sits in the middle of the sheet instead of at the left edge.

## 1.8.1 (2026-12-06)

- SOS can be ended by a dispatcher (Brew extension `emergency-clear`,
  brew-server 26.12.20 / public 1.22.24 and newer): the server sends
  `SERVICE_EMERGENCY_CLEAR` (0x2A), the app switches SOS off, stops
  transmitting, shows "SOS ended · Ended by the dispatcher" in the status
  card, vibrates and confirms to the server. SOS can be started again by
  hand at once. The extension is only used when the server offers it, so
  nothing changes on TetraPack and older servers.
  *(not yet verified on a device)*
- SOS: the hold time is a setting, 0.5 to 5 seconds (**Settings > SOS**,
  2 seconds as before unless changed).
- While the SOS key or button is held, a bar on top of every tab fills over
  the hold time ("SOS starts: keep holding"), so the key visibly does
  something before the emergency call comes on. Letting go cancels. On a PoC
  radio the key also brings the app to the front.
  *(not yet verified on a device)*
- Fixed in 1.8.0: on the iPhone the PTT, SOS and loudspeaker buttons had
  slipped down behind the tab bar, and on Android they stood a little too
  high above the navigation bar.

## 1.8.0 (2026-12-06)

- SOS works as on a real radio: hold the SOS button for two seconds and the
  emergency call is on; hold it for two seconds again and it is off. While it
  is on the radio transmits without a break (the PTT stays down by itself),
  takes the channel again when it loses it, and keeps the talkgroup. Before, the SOS button only talked while it was held.
  *(not yet verified on a device)*
- A red, blinking alarm bar "SOS ACTIVE" stands on top of every tab with the
  group, the priority and the running time; the status card, the Live
  Activity and the Android notification show the emergency too. Holding the
  bar for two seconds also ends the emergency call.
- Hytera P60: the orange key on top is the SOS key, with nothing to set up.
  On other PoC radios any key can be taught as the SOS key (Settings > Keys
  and accessories, device "Custom"), and the SOS key can be switched off.
  *(not yet verified on a device)*
- SOS has its own page in the settings. The emergency call goes to the
  selected talkgroup or to an SOS talkgroup of your choice: the radio moves
  there for the emergency call and back afterwards. The SOS priority is 12 to
  15: 15 is the TETRA emergency call, which a Brew server lets through
  everywhere and reports to the dispatchers; 12–14 only interrupt lower
  calls. The SOS button and the SOS key are switched there too.
- A PTT press while the connection is down no longer looks granted.

## 1.7.3 (2026-12-04)

- iOS Live Activity on the Lock Screen: the talker's name now stands small
  below the callsign, as in the call log and Last talkers (own contact, else
  the name the radio sent, else the first name from RadioID). The Dynamic
  Island is unchanged. *(not yet verified on a device)*
- iOS builds (push, release, TestFlight) run on the self-hosted Mac without
  the Rust build cache, whose saving hung there.

## 1.7.2 (2026-12-03)

- The connection settings and the README now say that the app is meant for
  private Brew servers and should not be connected to the TetraPack core
  directly: apps are not wanted there, and transmitting may get the account
  blocked.

## 1.7.1 (2026-12-03)

- Connection quality: the bars now come from the ping alone. In 1.7.0 the
  "drop-outs" counted in the received speech pulled the level down, and
  they were counted wrongly (a change of talker counted as a gap), so a
  phone on a fast connection with a 50 ms ping showed "Poor" all the time.
  Late speech and drop-outs are still shown in the sheet, under "Received
  speech", but they also depend on the talker's connection and no longer
  move the bars; pauses between two transmissions are no longer counted.
- The limits: a usual ping below 125 ms is very good, below 250 ms good,
  below 500 ms fair. New is the ping variation (how much the ping changes
  from one measurement to the next: below 40 ms very good, below 100 ms
  good, below 200 ms fair), because a changing delay is what makes
  audio drop out, not a steady one. The worse of the two sets the bars.
- The ping graph has a scale: milliseconds on the left (it grows with the
  slowest ping shown), the last minute from left to right with a mark every
  10 seconds.
- A ping that was waiting while iOS had the app suspended is no longer
  counted as unanswered.

## 1.7.0 (2026-12-03)

- Connection quality. The status pill ("Online") shows four bars like the
  signal bars of a radio: very good, good, fair, poor, and "No answer"
  when the server stops answering. With a poor connection the radio screen
  says so under the group ("Weak internet connection", with the ping and
  the share of late speech), so that missing audio can be told apart from
  a quiet channel. *(not yet verified on a device)*
- A tap on the pill opens the connection sheet: the ping with its history,
  jitter, late speech in the last minute, drop-outs in the last five
  minutes and reconnects since the app started. Disconnect, and on Android
  Quit app, are buttons at the bottom of that sheet, always in view; both
  ask once. Before, the tap opened a menu with these two.
- How it is measured: a WebSocket ping on the Brew connection every 10
  seconds (every 2 seconds during voice and while the sheet is open), which
  every server answers by itself, so it works with any Brew server and
  nothing changes in the Brew messages. Jitter, late speech and drop-outs
  come from the spacing of the received voice frames. The levels: ping
  below 150 ms very good, below 300 ms good, below 600 ms fair, above that
  poor; late or uneven speech lowers the level. These limits are a first
  setting and may change after tests on real connections.

## 1.6.9 (2026-12-02)

- Android: update reminder. When the app starts (at most every 12 hours)
  it asks GitHub for the newest release and, if it is newer, shows what is
  new with Install / Later / Skip. Install downloads the file that fits
  this installation (phone universal, arm64 or 32-bit, or the PoC radio
  version, told apart by the build number and the key service), checks it
  against `SHA256SUMS.txt` and opens Android's installer; the first time
  Android asks to allow installs from the app. Settings > App update shows
  the installed version and kind, checks by hand and switches the reminder
  off. *(not yet verified on a device)*
- Releases are published as soon as the Android build is done; the iPhone
  file is added when the iOS job finishes.

## 1.6.8 (2026-12-02)

- PTT refused: instead of the bar at the bottom ("PTT denied: 2635277 is
  talking") the status card on the Radio tab shows for three seconds who
  holds the floor, the callsign big and the ISSI small below it ("PTT
  denied · talker active"). Other reasons (no talkgroup selected, …) show
  there as text. On the other tabs the bar at the bottom stays.

## 1.6.7 (2026-12-01)

- Hytera P60 and related PoC radios: a plugged speaker microphone is used
  for transmitting. The radio's audio driver only switches to it when an
  app announces a PoC call (the `poc_status` driver parameter, as the
  radio's own PoC app sets it); the app now does that while the microphone
  is open, for PTT and for full-duplex calls. Before, the built-in
  microphone stayed in use. Settings > Keys and accessories shows the
  microphone inputs Android lists. *(seen working on a P60)*

## 1.6.6 (2026-11-30)

- Callsign first: talkers, the call log and senders in group chats show the
  callsign from the RadioID.net list on top, and small below it the name
  and the ISSI ("Guenter · 2621234"). The name a radio or server sends no
  longer replaces the callsign. Without a callsign the name stays on top
  with the ISSI below.
- A text message takes the position with it: with location reports on, a
  LIP report goes out right before every SDS, so services that answer by
  position (for example "wx" on a weather service number) know where you
  are. Switch: Settings > Location > "Also send with a message" (on).

## 1.6.5 (2026-11-30)

- GPS fix for Android and PoC devices: the Hytera P60 never sent a position
  although its GPS had a fix, because Google's fused location provider stays
  silent there. PoC radios now read the device's own GPS, and every Android
  device switches to it by itself when no fix came within 30 seconds.
  *(seen working on a P60)*
- iPhone and Android: Settings > Location shows when the last position
  report was sent and when the last fix came, with seconds (or why there is
  no fix). "Send position now" answers with a note.

## 1.6.4 (2026-11-29)

- Group SDS. "New message" has a choice "Subscriber (ISSI) | Group (GSSI)":
  a typed number is sent to that kind of address, and on "Group" the list
  shows your talkgroups. A group message asks for no delivery report (every
  member would answer).
- Group chats show the sender above each received message (name from your
  contacts, the radio or RadioID.net, one colour per sender), the subtitle
  "Group · GSSI …" and the line "To everyone in … · no delivery report"
  above the text field. The conversation list shows the sender in front of
  the last message.
- A group SDS for a group that is not in your list gets its own
  conversation "TG <GSSI>" with the group icon (before, it looked like a
  private chat and the sender was lost). The sender is now stored with the
  message.
- Writing to a group: "Message" in the group menu on the Radio tab (next to
  "Edit groups") and a message button on every row of Contacts > Groups
  (not on small PoC screens, the group menu has it there).
- Note: radios on a FlowStation receive a group SDS from the app only when
  the station and the server use the `group-sds` extension; app to app works
  with any brew-server. *(not yet verified on a device)*

## 1.6.3 (2026-11-29)

- iOS bundle id is now `org.tmoaustria.tetraterminal` (was
  `org.tetra.terminal.tetraTerminal`). iOS installs it as a new app beside
  the old one: connections, contacts and messages have to be set up again,
  then the old app can be deleted. Android keeps its id and updates as before.
- The iOS test builds from every push (ios.yml) use the bundle id
  `org.tmoaustria.tetraterminal.dev` and the name "TETRA Dev", so they
  install beside the TestFlight app instead of clashing with it.
- TestFlight: `testflight.yml` signs the app and uploads it to App Store
  Connect, started by hand or by a version tag.

- README: section "Voice codec and audio chain" lists what was changed in
  the ACELP codec and in the audio path around it compared with the
  original. The feature table renders as one table again.
- Calls and messages are marked as checked on a device.
- Earpiece in calls: the call screen has its own loudspeaker / earpiece
  button, next to the keypad, in every call once it no longer rings here
  (before, the switch was only on the Radio tab, and hidden there on PoC
  radios). *(not yet verified on a device)*
- Android: the earpiece really plays. Android only routes voice-call audio
  to the earpiece, and the app played everything as media audio, so the
  switch had no effect. In earpiece mode the player now runs as voice-call
  audio (with the earpiece chosen as communication device on Android 12+);
  loudspeaker and headset stay at media volume as before. The player is a
  vendored copy of `flutter_pcm_sound` 3.3.3 with this one addition.
  *(not yet verified on a device)*
- Echo and feedback in full-duplex calls: the other party heard
  themselves, loud, through the loudspeaker. The echo canceller never saw
  the received audio. On iOS the voice processing only cancels what plays
  through its own audio unit, and the received audio played through a
  separate one: during a full-duplex call it now plays through the
  microphone's engine. On Android the platform echo canceller only takes
  voice-call audio as its reference: a full-duplex call now runs entirely as
  a voice call (call mode, voice-call playback, voice-call microphone
  source), on the loudspeaker as well, at call volume like a phone's
  speakerphone. Group calls and PTT are unchanged. *(not yet verified on a
  device)*
- iOS: switching to the loudspeaker or the receiver on the system call
  screen is kept and the app's button follows, instead of the app switching
  back at the next audio change. *(not yet verified on a device)*

## 1.6.2 (2026-11-27)

### Contacts
- Search field on top of the Contacts tab, like in a new message: type a
  number, a name or a callsign. It searches the own contacts and the
  RadioID.net list; a callsign with several IDs lists each ID in its own row.
  A number that is not saved can be called or written to directly.
- Every row has a message and a call button. Tapping a row that is not a
  contact yet offers to add it.
- Favourites: a contact can be marked as a favourite and is then listed on
  top of the Contacts tab.
- Speed dial: a favourite can carry a code of `*` or `#` and up to four
  digits (for example `*1`), set in the contact form. Dialling the code on
  the keypad shows the favourite and calls its ISSI. A code belongs to one
  contact at a time.

### iOS
- Dynamic Island: RX / TX is centred under the timer, and the standby pill in
  the expanded view no longer runs into the rounded corner.

### Other
- The app logs in as `TetraTerminal/<version>` (was `TetraBrewTerminal`).
- README brought up to date, this changelog added.

*(not yet verified on a device: all of the above)*

## 1.6.1 (2026-11-27)

### Android builds
- Two Android variants. The normal APKs no longer declare the Accessibility
  key service, because Google Play Protect blocked the app on ordinary phones
  with it. `TetraTerminal-<version>-poc.apk` (arm32 + arm64) keeps the service
  for PoC radios such as the Hytera P60. `app/tool/android_variant.py`
  switches between `phone` and `poc`.
- Test builds are signed with a fixed key when the keystore secrets are set in
  the repository, so a new build installs over the previous one. The build log
  prints the certificate it signed with.

### Calls
- While the app is on screen an incoming private call rings inside the app
  only; the notification is used in the background and on the lock screen.
- The app switches to the Calls tab for an incoming call and stays there
  after answering.
- In-call keypad three keys wide like a phone, sized to the space that is
  left, so the hang-up button stays visible on small screens (Hytera P60).
- Call and message buttons on every contact row.

### Messages
- New message screen: search field on top; type a number or search by name or
  callsign across Contacts, Groups and the RadioID.net list. A callsign with
  several IDs lists each ID in its own row.
- Tone for an incoming SDS, and a notification when the app is in the
  background. Switch under Settings > Calls and background.
- Unread counters per conversation and on the Messages tab.
- Messages are kept across restarts, per connection profile (newest 500).
  Long press deletes a conversation.

### App
- Android: the Back key sends the app to the background instead of closing
  it. "Quit app" is in the connection menu at the top, next to
  Connect / Disconnect.
- Connection form: no placeholder in the username field, plain "Password"
  hint, the talker name field is called "Call" in both languages and is
  written in capitals, "Phone prefix" for the telephone prefix.
- About: both authors listed under Developers.

*(Calls and messages were checked on a device on 2026-11-27. Not yet
verified: Play Protect accepting the phone APK, Back / Quit app.)*

## 1.6.0 (2026-11-27)

### Calls
- Incoming private calls ring like a phone call. iOS uses the system call
  screen (CallKit) with accept, decline, mute and keypad; Android shows a
  ringing call notification with Answer and Decline that opens full screen
  over the lock screen. New plugin `app/packages/tetra_call`. Switch
  "Ring on incoming calls", on by default.
- Ring tone can be chosen: the system ring tone picker on Android, four
  bundled tones on iOS (`app/tool/make_ringtones.py`).
- Keypad: compact layout on small screens so the call button stays visible.

### Settings
- A short menu with pages (Radio, Calls and background, Audio, Display, Keys
  and accessories, Location, Callsign database) instead of one long list.
  No Save button; a page applies when it is left.
- German and English, switchable while the app runs, with a language chooser
  on first start. English texts in the code are the keys of
  `app/lib/ui/l10n_de.dart`.

### Audio
- Android: automatic transmit level like on iOS, with up to 24 dB of gain for
  quiet microphones (PoC radios).
- Microphone level automatic or manual.

### PoC radios
- First start on a PoC radio: hardware PTT on, on-screen buttons hidden,
  audio preset, and a prompt to switch on the background key service.

### Other
- The Basestation login mode is hidden; the app always logs in as a Terminal.
- Android: the ongoing notification no longer has a Talk / Stop button.
- A group picked by hand or with the knob is shown at once.
- CI: build files download as they are (no zip), named
  `TetraTerminal-<version>…`.

*(Incoming call ringing was checked on a device on 2026-11-27. Not yet
verified: ring tone picker on the P60, bundled iOS tones, language chooser.)*

## 1.5.0 (2026-11-26)

### Radio screen
- New radio screen: one header row with callsign, link state and connection
  profile; status card with the group in use and the group drop-down; one
  level meter (RX while listening, TX while transmitting); last talkers fill
  the room the screen has. Compact layout on small displays.
- Scan: the card shows the group that is heard, holds it after the call
  (0–60 s, default 15) and PTT answers there.
- The SOS and loudspeaker buttons can be hidden.
- Talkgroups are managed under Contacts > Groups and can be reordered.

### PoC radios (Android)
- New plugin `app/packages/poc_ptt`: hardware PTT key (key code, broadcast,
  background key service), channel knob for talkgroups, status LED.
- Device profiles: the Hytera P60 works without teaching keys; Custom for
  other radios, with the last key seen shown for diagnosis.
- The knob announces the chosen group by speech.
- No silent audio stream in the background while the status service runs
  (it was audible as hiss on PoC radios).

### Audio
- **Codec change:** fixed the transmit chirp. The ETSI ACELP reference code
  (`tetra_core/third_party/tetra-codec`) relies on signed overflow in
  `L_add` / `L_sub`, which clang at -O2 optimised away. The encoder then
  produced a bitstream that radios played as short bursts around 2.7 kHz.
  The two functions do their arithmetic unsigned now (same result as the
  reference), the codec builds with `-fwrapv`, and a test pins the encoder
  output to the reference bitstream. Nothing else in the codec was changed;
  the decoder is untouched.
- Transmit noise suppression through speexdsp in the Rust core.
- Receive audio: boost, level control target, maximum level, test tone.

## 1.4.0 (2026-11-25/26)

First version of the rebuilt app.

### Interface
- New adaptive interface: Cupertino on iOS (floating glass tab bar, large
  titles, grouped lists), Material 3 on Android. Radio screen with PTT in the
  thumb zone, phone-style keypad and in-call screen, message bubbles.
- Appearance: automatic, light or dark.
- PTT button mode hold or toggle, with a configurable auto-stop.
- Loudspeaker / earpiece switch on the radio screen.
- Settings footer with logo, version and credits.

### Connections
- Connection profiles: several servers and ISSIs, switched with one tap.
  Talkgroups and the home network are per profile. Passwords moved from the
  preferences to the keychain.
- Reconnect on resume; optional keep-alive so calls come in with the screen
  locked.
- One User-Agent with the app version everywhere
  (`TetraBrewTerminal/<version>`); a test keeps pubspec, Cargo.toml and the
  Dart constant equal.
- `REREGISTER` is followed by `AFFILIATE`.

### Server extensions (only used when the server offers them)
- The core reads the server's `X-Brew-Extensions` offer. Without an offer
  nothing changes, so TetraPack and other servers see a plain terminal.
- `mni` (Multi Network): the terminal names its home network, tags groups of
  linked networks and shows the network list.
- `group-access`: refused groups are greyed out, listen-only groups have PTT
  off (SOS still works).

### Contacts and calls
- Contacts tab with own contacts (ISSI, name, note) and search.
- RadioID.net callsign database, downloaded in the background. Names follow:
  own contact, the name the radio sent, RadioID callsign, ISSI.
- Calls tab with Recents next to the keypad.
- Talker names sent as 8-bit text are decoded correctly.

### iOS
- Live Activity on the Lock Screen and in the Dynamic Island with group,
  talker and timer, and a home screen / Lock Screen widget
  (`app/ios_widgets`, `app/packages/tetra_live`).
- Background audio playback fixed.
- Own microphone capture (`app/packages/tetra_mic`): the converter is rebuilt
  when the audio hardware changes mid-recording.
- Group calls and PTT play at media volume; the voice-call mode is used only
  in full-duplex calls.
- Playback is converted from 8 kHz to 48 kHz in the app.
- Automatic transmit level; optional recording of own transmissions as WAV.

### Android
- Foreground service with an ongoing status notification that keeps the app
  running in the background.

### Audio (both platforms)
- 300 Hz high-pass before the encoder.
- Switchable transmit noise suppression and receive level control.
- Transmit buffer: voice frames are held before pacing (240 ms by default,
  180 ms to about 1 s selectable), which removed the beeps caused by frames
  arriving late at the base station.

### Location
- LIP location updates keep running in the background.

### CI
- Android workflow builds on a GitHub-hosted runner in forks (upstream keeps
  its own runner). iOS workflow runs on `macos-26` with Xcode 26.

## 1.3.0 (2026-11-24, ysamouhos)
- Savox BTH-101 Bluetooth PTT headset on Android (SPP PTT, SCO audio).
- Headset PTT answers a ringing incoming call.

## 1.2.1 and earlier (2026-11-04/05, ysamouhos)
- Original app: Rust core with the Brew protocol, call engine, SDS, LIP and
  the ACELP codec; Flutter interface for Android and iOS; release workflow.
- Microphone capture at 16 kHz with decimation, gain setting, look-ahead
  limiter, end-of-speech fade-out and PTT hang-over.
