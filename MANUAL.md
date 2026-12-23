# Jam Session manual

Jam Session turns a band practice recorded on a Zoom R16 into mixed songs
published as an album. A recording becomes a **session**: one document
(`name.jamsession`) holding the recording, losslessly compressed, and
everything you do to it. There's no saving: every change is kept as you go,
and Edit > Undo goes back through them.

## Importing a recording

File > Import Recording… (⌘I), or Import on the welcome window. Choose the
R16 project folder (or several, for a practice recorded in parts). The
import window then shows:

- a player with the recording's waveform and the songs it found, so you can
  listen and tell who's playing;
- **Session Date**. The album title is filled in with the date and the
  recording's description (from the folder's name), e.g.
  "2025-10-31 jaxprax room mics", and can be changed later in Session Settings;
- **Band**: the band is recognised from its known songs ("Recognizing…",
  then "Recognized as …"), or pick one, or "No band". Import waits until
  there's a choice;
- **Move source recordings to trash after import** (off by default; the
  session keeps everything needed to rebuild the R16 folder).

Import asks where to save the session, starting with the band and the date,
e.g. "jacks-and-aces-2025-10-31.jamsession" ("-2" and so on if there's one
already; just the date without a band), in the folder you last saved one in
(at first `~/Music/Jam Session/Sessions`). Cancel goes back to the import
window. Replacing an existing session moves it to the Trash.

The audio is copied as FLAC in the background meanwhile, with a bar
showing how far it has got (the tracks are encoded several at once, and
each FLAC is checked against the original).

From an SD card or another removable or external drive (or the R16 over
USB), the recording is first copied off it in one pass, with a bar, how many
GB of how many, the speed and about how long is left; the player,
recognition and encoding then work from that copy, which is removed
afterwards. (Reading the card for all of them at once was several times
slower: about 2½ minutes for a 4 GB practice this way, against 7.) Cancel,
or Esc, stops at any point and removes what was copied.

The new session
has the band's default mix, the songs found, and names guessed from the
band's song library (in italics with "?" until confirmed).

A recording of just two tracks is taken to be the R16's built-in stereo
mics (the `stereo-mics` setup, whichever two tracks they were recorded on,
usually 7 and 8): its tracks are named mic L and mic R, panned left and
right and linked as a stereo pair, and songs are found the way that suits room mics. This works with or
without a band.

## The session window

From the top:

- **Transport bar**: the master level (the whole mix, with its meter under
  the slider; double-click the value for 0 dB), play/pause (Space), loop,
  the time, go to start, Split, Add, zoom out, zoom in, zoom to fit, zoom
  to the active song, follow
  the playhead, and at the right **Session Settings…** (also File > Session
  Settings…, ⌥⌘I): the album details (date, album title, disc, notes) and
  loudness, the rooms the tracks' ambience and reverb sends go to, a
  summary with **Move R16 Recording to Trash…** (once the session's made,
  it has its own copy of the audio; disabled when the recording's gone or
  its drive isn't connected), and the band's default mix.
- **Song lane**: a coloured title bar per song, two lines high, showing as
  much as fits. The first line has the name, then 🔍 (Identify Song: the
  matches pop up from it; click one to name the song) and ⓘ (the song's
  info: below), and the length at the right. The second line has the fades,
  "In [slider] 1.0s" at the left and "Out [slider] 1.0s" at the right. In
  the middle, two lights you can click, one above the other (labelled
  Include and Fingerprint where there's room): album export (a ring in a
  ring) and fingerprint. Fades go from 0 to 3 s and are 1 s by default; click or
  drag along a fade's slider, or double-click it for 1 s. The song lane and
  the time ruler stay in view; only the tracks scroll up and down between
  them.
- **Tracks**: a header per track on the left (instrument, name, mute, solo,
  level, pan knob, meter) and its waveform, under the time ruler. Turn the
  pan knob by dragging up (right) or down (left); double-click it to centre
  it (in a song, to the session's pan). While turning, it shows L or R 1–90
  (90: hard left or right). A stereo pair has one header across its two
  tracks (see Stereo pairs).
- **Track editor**: the selected track's settings open below it (below
  both halves of a stereo pair), across the window (see below).
- The **song list** is a sidebar, hidden at first (the sidebar button, or
  View > Show Sidebar, ⌃⌘S); the session remembers whether it's shown.
  Songs left out of the album are grey.

### Moving around

- Click in the tracks to move the playhead. ← → move it to the previous or
  next song start or point 5 seconds before a song's end (to hear it end).
  Tab / ⇧Tab move it to the next / previous song's start, zoomed to the
  song. Click a song's title to move it to the song's start (playing or
  not); if the song wasn't active, it's zoomed to as well. Drag along the song lane, or
  scroll, to see more. = (or +) and - zoom; ⌘0 zooms to fit (again: ten
  minutes around the playhead). Pinch and scroll work too. Zoomed to fit,
  the whole recording stays fitted as the window resizes.
- Follow (the → button, off to begin with) keeps the playhead in view while
  playing.

### The active song, and the selected track

Songs aren't selected: the song the playhead is in is the **active** song.
Its band in the tracks is a little brighter and the other titles are dimmed.
Clicking a title, Tab / ⇧Tab, ← →, or a row in the song list moves the
playhead into a song and so makes it active; while playing, each song
becomes active as the playhead reaches it. Zoom to the active song with
the toolbar's zoom-to-song button (beside zoom to fit), or View > Zoom to
Song (⌘2).

A **track** is selected by clicking its header; click it again, or click
below the tracks, to deselect it. View > Deselect All
deselects the track and clears the timeline selection. A selected track's
waveform is drawn yellow (orange in light mode). Mute, solo, the level
slider and the pan knob don't change the selection.

**Song override** (the checkbox above the track headers): when it's on and
a song is active, the song's name shows under it, and the track
headers' mute, level and pan and the effects are that song's.
The track headers (with the song's name above them) are outlined in the
song's colour, and each
level slider and pan knob has a tick at the session's setting; everything
outside the song is washed out and the selected track's
waveform is yellow only inside it. Off, or with no song active (the
playhead between songs), no song is named, and they're the whole
session's.

### A song's info

ⓘ in a song's title pops up its number, name and length (with Confirm for
a guessed name), **Suggest Levels** for it, and where it was last published
(with Show in Finder). Rename a song with the pencil after its name in the
title (the playhead stays put), or Song > Rename Song (⌘R).

### The track editor

A selected track's settings open below it: knobs for the EQ, compression and noise gate (Dyn), and the ambience and reverb sends
(level and pan are in the track's header), in three groups, each titled on
its side at its left, with its buttons (details ⋯, revert) at the bottom. The area under the track's
header is shaded with it, as one. With Song override on, they're the active
song's settings: they sit as near the song's left edge as they can while
staying in view (following the timeline's zoom and scroll), and the song's
edges carry on down through their row, behind them. A song follows
the session's setting until you change it there; a tick on a knob's arc
marks the session's setting, the label turns highlighted (and the arc
orange) when the song has its own, and the revert icon (↶, by the value)
goes back to the session's. Every revert-to-the-session's button is that
icon.

Turn a knob by dragging up or down (Option-drag to turn it finely); its
coloured arc runs from the bottom, or for EQ gain and pan from the middle, to
its value. Double-click a knob to reset it (in a song, to the session's
setting). Knobs and sliders change as you drag, and a whole drag is one undo step.

### Effects

- **Level** (−36 to +12 dB) and **pan**, in the track's header. Double-click
  the level slider for 0 dB (with Song override, for the session's level).
- **EQ**: three knobs (±12 dB), the gains of the eight-band EQ's 3rd, 5th
  and 7th bands (at first bells at 100 Hz and 1.16 kHz and a high shelf at
  7 kHz; each knob is labelled with its band's frequency). The ⋯ at the bottom
  of the group's side, left of the knobs, shapes all eight bands (below).
- **Compression**: none to heavy (labelled with its threshold, or Off), after GarageBand's: the threshold goes
  down to −40 dB at about 1.8:1 (Apple's compressor has no ratio setting, so
  it's a head room that averages that: gentler just over the threshold,
  firmer near 0 dB), 23 ms attack, and make-up gain of 0 dB at none, +1 dB
  halfway (a −20 dB threshold) and +6 dB at the most. While playing, a red
  arc drawn over the knob's blue one shows how far it's turning the track
  down (the whole way round is 20 dB).
- **Noise gate**: silences the track when it's quiet (hum, bleed); labelled
  with the level it closes below (or Off); turned up, it closes at louder levels, up to −30 dB. Its arc turns yellow while
  it's closed (silencing the track).
- **Dynamics details**: the ⋯ at the bottom of the Dyn group's side pops up the
  compressor's and gate's settings, each with a small slider: threshold,
  ratio (Apple's head room, shown alongside), attack, release, make-up gain;
  the gate's "closes below" (its expansion follows its knob). Moving the
  Threshold slider moves the Compression knob but leaves make-up gain alone;
  turning the knob again sets both as usual. While playing it also shows the
  level going in (both thresholds marked) and the attenuation. It stays open
  while you turn the knobs; its ✕, Esc, the ⋯ again, or selecting another
  track closes it.
- **Ambience** and **reverb** (under Sends): sends to two shared rooms, chosen in
  Session Settings (small room to cathedral). Each knob shows its send
  level in dB (halfway is −6 dB, all the way 0 dB), or Off.
- **Master level** (in the transport bar), and a peak limiter so the mix never clips.

**EQ details.** The EQ group's ⋯ pops up all eight bands on a graph
(below the knobs, or above them when there's no room, so they stay in view; so does the
compression details pop-up):
a low cut, a low shelf, four bells, a high shelf and a high cut (the cuts
start off). The three knobs are the 3rd, 5th and 7th bands' gains, so
turning one moves its point, and dragging the point turns the knob (turning a
knob also switches its band on). Drag a band's point across
for its frequency and up or down for its gain (±18 dB). Click one to work
on it below the graph: its Enable switch (click on, click off, lit in the
band's colour; an off band's other controls are dimmed), its type, its frequency and gain as numbers, and
a knob for its width (bells, in octaves). Dragging an off band's point turns
it on. Click elsewhere on the graph to deselect it. Flat puts all eight back. While playing, the track's spectrum is
drawn behind the curve: grey before the EQ, teal after it, with a line at
the recent peaks that falls slowly, so bursts like cymbal crashes show.
With Song override on, the EQ is the song's own: the session's curve is
drawn dashed behind the song's, a knob whose band differs shows the
session's setting as a tick (double-click: back to it), and the revert icon
above the EQ's ⋯ (or in the pop-up) puts all eight bands back to
the session's. The pop-up stays open while you turn the knobs; its ✕, Esc,
the ⋯ again, or selecting another track closes it.

Sessions saved when the three knobs were a separate EQ (a 120 Hz low shelf,
a 1 kHz bell and a 6 kHz high shelf, with the eight-band EQ switched on
instead) open sounding the same: a knob that was turned makes its band that
shape, and a song (or session) that had the eight-band EQ on keeps its bands.

Mute and solo are in the track headers. Solo is for listening and isn't
saved. Muted waveforms are grey (and soloing greys out the others); a muted
selected track is a washed-out yellow.

### Stereo pairs

Track > Link as Stereo Pair, or Control-click a track's header, pairs the
selected track with the one below it (the last track: the one above), e.g.
room mics left and right. The other track takes this one's effects and sends; the
upper one is panned hard left and the lower hard right, and the lower one
moves up to sit just below the upper. The pair has one header across both
its tracks: one name ("mic L + mic R", or just "mics" if both are called
that; renaming it renames both), one mute and one solo button, one level
slider for both, and a **balance** knob in the pan knob's place. Each half
keeps its own level; the slider shows the louder half's and moves both
together, and the balance shows how far the other is below it: in the
middle both are at the level; turned toward one side, the other half gets
quieter, until all the way over it's silent. Double-click the slider for
0 dB (keeping the balance), the knob to centre it (in a song, both back to
the session's). Under them, both halves' meters. Every other setting, the
EQ, mute, solo and trims are the same for both, in the session and in
songs; dragging the header moves both.
Track > Unlink Stereo Pair (or the header's menu) separates them again.

## Songs

- **Edges**: drag a song's edge in the song lane. Where one song starts as
  the one before ends, grab just right of the line for the start, just left
  for the end.
- **Add**: drag across the tracks to select a span of time, then Add (or
  Song > Add Song from Selection, ⇧⌘A). Only the part not already in a song
  is used; Add is disabled if there's none.
- **Split** at the playhead (⌘T), **Merge with Next** (⌘J), **Delete** (the
  Delete key).
- **Names**: rename with the pencil after a song's name in its title (when
  there's room for it), or Song > Rename Song (⌘R, the active song).
  Guessed names show in italics with "?"; Confirm (⌘K) accepts one.
- **Identify Song** (🔍, or Song > Identify Song) compares the song with the
  band's known songs and lists the closest, with how alike they are (green:
  confident; yellow: maybe). Click one to name the song.
- **Identify All Songs** (Song menu) does that for every song that's
  untitled or has a guessed name, as import does: a confident match names
  the song, a likely one names it as a guess to confirm, and songs you've
  named are left alone (one undo step). Import only names songs when the
  band is known (recognised, or picked).
- **Album export** and **fingerprint** switches (also ⇧⌘E and ⇧⌘F, and the
  lights in the song list and the song's title bar, where an off light just
  goes out). A song left out of the album has its title in a desaturated
  version of its colour. Songs keep their numbers whether they're
  exported or not.
- **Trims**: in the active song, each track's lane has a handle at each end
  (a thin blue bar); drag one in to cut a late start or noodling at the end,
  for that track in that song (Song override needn't be on: trims are
  always the song's). The cut part is washed out.
- **Suggest Levels** (Song menu, or the song's Levels box) sets a song's track
  levels to bring it back to the session's usual balance; with no song
  active, the menu item does every song. Song > Reset All Track Edits puts
  every track in the active song back to the session's settings.

## Playing

- Space plays and pauses; Return (Transport > Play from Start) plays the
  timeline selection from its start, or else the active song from its start;
  Home goes to the start.
- **Timeline selection**: drag across the tracks to select a span (tinted,
  with a bar along the bottom of the tracks). Playing starts at its start
  and stops at its end. A click in the tracks, or Esc, clears it.
- In a song you hear its fades as they'll be published, and playing
  pauses at its end (play again to go on).
- **Loop** (the ⟳ button, ⌘L) plays the timeline selection, or else the
  active song, over and over. It can be switched on and off at any time.

Messages (and what went wrong) pop up over the timeline and fade away.

## Publishing

File > Session Settings… (⌥⌘I, or the button at the right of the transport bar) edits the album
details, which are also in the Publish sheet: date, album title, disc (for
an album of several sessions; a number, or empty for none) and notes.

The **album title** is also the album folder's name, without any of
/ \ : * ? " < > | (the folder's name shows below the title when it differs).
album.json carries the title only when it differs from the folder's name.
Changing the title of a published album moves it: publishing again puts
its songs in the new folder, moves this session's MP3s out of the old one
(to the Trash), and puts the old folder in the Trash too if nothing else is
left in it. The songs keep their IDs, so snowmound.com keeps their plays.

File > Publish… (⇧⌘P) renders every song included in the album export and
writes MP3s:

- **Destination**: the band's album folder (from its settings) or any folder.
- Files are named "NN Title.mp3" (NN: the song's number in the session),
  tagged with title, artist (the band), album, track, disc, date, and the
  song's ID, so publishing again replaces the same song (and snowmound.com
  keeps its plays and votes). This session's earlier MP3s in the folder go
  to the Trash; other sessions' stay. album.json is updated.
- **Normalize loudness** (on by default, −14 LUFS) turns each song up or
  down to the same loudness, with a limiter keeping peaks under −1 dBFS.
  It's saved with the session.
- **Add fingerprinted songs to the band's song library**, so they're
  recognised in future sessions.
- Songs fade in and out by their fade settings.

Publishing can't be undone, and it clears Edit > Undo's history (undoing an
earlier step would also forget where the songs were published, which the next
publish needs to replace them).

## The band's default mix

File > Save Mix as Band Default… saves the session's mix (each track's name,
instrument, settings, order and stereo pairing, and the master) as what the band's new
sessions start with. File > Use Band Default Mix applies it to this session
(one undo step). With nothing saved yet, the band's old REAPER template
gives rough levels, pans and sends.

## Keys

| Key | |
|---|---|
| Space | Play / pause |
| Return | Play from the start of the timeline selection, or else of the active song |
| Home | Go to the start |
| ⌘L | Loop on / off |
| Tab, ⇧Tab | Playhead to the next / previous song's start, zoomed to it |
| Esc | Close a pop-up, else clear the timeline selection |
| ← → | Playhead to the previous / next song start or 5 s before a song's end |
| = or +, - | Zoom in, out (also with ⌘) |
| ⌘0 | Zoom to fit |
| ⌘2 | Zoom to the active song |
| ⌘T | Split the song at the playhead |
| ⌘J | Merge with the next song |
| ⇧⌘A | Add a song from the timeline selection |
| Delete | Delete the active song |
| ⌘R | Rename the active song |
| ⌘K | Confirm a guessed name |
| ⇧⌘E | Include in album export on / off |
| ⇧⌘F | Fingerprint on / off |
| ⌃⌘S | Show / hide the song list |
| ⌘I | Import a recording |
| ⌥⌘I | Session settings |
| ⇧⌘P | Publish |

## Files

- Sessions: `~/Music/Jam Session/Sessions` by default.
- Bands and setups (settings, song libraries, default mixes):
  `~/Music/Jam Session/bands` and `setups` (or `$JAMSESSION_LIBRARY`).
- Caches (waveforms, loudness): `~/Library/Caches/JamSession`; safe to delete.
- MP3s need ffmpeg (`brew install ffmpeg`).
