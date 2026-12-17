# The watch: an early-warning duty officer game

Status: design, 2026-12-17. Not to be built until Tryst can take it
(see Constraints). The implementation plan is written then, against
trystd's Tryst API as it exists; nothing is prototyped in Rust first.

## Intent

A game for trylobite, and a showpiece of it: a native program that a
visitor can start from the shell, including on the site's Try page,
where the whole system boots in a browser.

The player is the duty officer at an invented Soviet early-warning post
in the early 1980s. Alerts arrive on the terminal with evidence that is
incomplete and sometimes contradictory. The player decides whether to
pass an alert up to command or to dismiss it as false, while a clock
runs. Most alarms are false. The tension is judging under uncertainty,
and a correct call is sometimes to wait or to do nothing.

The setting is real history (the Oko satellites' false alarm of
26 September 1983, Able Archer 83, the polar missile routes). The game
is original: an invented post and officer, no real person as a
character, and nothing taken from films about the same era.

Balanced ternary is the core mechanic, not decoration: every piece of
evidence is a trit, −1 (says no), 0 (unknown, silent, unclear) or +1
(says yes).

## Goals

- A short, complete game that runs in trylobite's console, in Tryst.
- Playable by someone who has never seen it and does not read much:
  started by typing its name, playing within seconds, learnable without
  instructions.
- Plausible incidents: each one reads as something that could have
  happened at such a post.
- An engine that later carries a second role (Dead Hand) and a story
  mode without being rebuilt.

## Non-goals (for the first version)

- Dead Hand and story mode themselves (see Later).
- Sound, colour beyond what the console already supports, or a mouse.
- Saving progress between runs.
- Networked or multi-player play.

## Anti-goals

- Wasting a visitor's time: no instruction screen, no menu before play,
  no long reading.
- Spectacle or glorification. There is no explosion, no win by
  launching, no score for destruction. A real attack is the worst case
  in any outcome, and the text stays sober.
- Real installations. Geography and regions are real; every base,
  post, radar site and missile field name is invented.
- A recreation of any film or existing game.

## Constraints

- **Language.** Tryst, once it can take the job. That needs at least
  heap collections, files, threads and floats in Tryst's standard
  library (Tryst stage 3 and trystd in Tryst, per docs/roadmap.md).
  Until then the design waits; it is not written in Rust first.
- **Console.** trylobite's console understands the ANSI escapes top
  and vi already use (clear, cursor position). Keys are read one at a
  time, as vi does. Terminal size comes from IO_WINSIZE (as `stty`
  shows).
- **Try page.** The browser terminal is 80 columns by 24 rows. The game
  must be fully playable at that size, with the map showing.
- **No timed read.** There is no read with a timeout. A real-time clock
  next to key input needs a thread reading keys while another runs the
  clock (threads exist: `rthreads`).
- **Speed.** The program runs on an emulated machine. Anything per
  character cell per frame must be cheap; heavy work (projecting the
  map) happens once per terminal size, not per redraw.

## How a watch plays

**Starting.** `dozor` (name is a builder's call, see below) starts a
short shift at once. Flags choose a longer one. There is no menu.

| Shift | Real time | Incidents |
|---|---|---|
| short (default) | 2 to 7 min | 1 or 2 |
| medium | 5 to 10 min | 2 or 3 |
| long | 7 to 15 min | 3 or 4 |

Shift time is compressed: quiet hours between incidents pass in a few
seconds, so real time is spent on incidents, not waiting.

**An incident.** Reports arrive over time, one line each, in a fixed
shape: source, what it says, then the trit. A player can play from the
trit column alone; the words are for those who read them.

```
POST 7 / WATCH 23:00-07:00        SHIFT TIME 02:14
--------------------------------------------------
SAT-2  launch flash, sector N-4        [+]
SAT-2  second flash, same sector       [+]
RADAR  no track yet                    [0]
WEATHER  high cloud over sector N-4    [0]
--------------------------------------------------
REPORT TO COMMAND IN  04:31
[E]scalate  [D]ismiss  [Q]uery
```

(The report column alone, as on a small terminal; at 80×24 the map
sits to its left.)

- The countdown runs in real time while new evidence keeps arriving.
  Waiting is a real choice with a cost.
- **Escalate** passes the alert to command. **Dismiss** reports it as
  false. Either ends the incident.
- **Query** asks one channel for more (a satellite recheck, the radar
  picture, the weather service). The answer comes after a delay and may
  come too late.
- If the countdown reaches zero, the post's silence is itself the
  report, and it counts as a dismissal made late.

**The first incident** of a short shift is an easy one: clear evidence
and a generous clock, so the controls make sense before it gets hard.

**The end of the shift.** A few lines: what each incident really was,
and how the player judged it. The truth is told at the end of the
shift, not after each incident, so doubt carries through the night. In
a short shift that is almost immediate.

## Scoring

Each incident has a truth (false alarm, or a real launch) and the
player's call (escalate, dismiss, or silence) with its time. The end
of the shift gives one line per incident, a judgement in words, not
points:

- a false alarm dismissed: correct; sooner is better.
- a false alarm escalated: the worst false call; command acts on it.
- a real launch escalated: correct; later is worse.
- a real launch dismissed or left silent: the worst outcome.

Base rate: real launches are uncommon but not so rare that "always
dismiss" wins. A starting point is about one incident in five, tuned
in play. A real launch is never the first incident of a shift.

## The map

- **Layout.** At 80×24 or larger (the Try page's size) the screen is
  split: the map on the left (about 44 columns at 80 wide) and the
  reports on the right (about 35), which the terse report lines fit.
  The map grows with the terminal. Below 80×24 the reports fill the
  screen and a key (M) swaps in a full-screen map until pressed again.
  Every visitor on the Try page sees the map from the first second.

- **Projection.** North polar azimuthal equidistant, centred on the
  pole, longitude 80°E pointing down: the USSR nearest the viewer,
  North America across the pole. The polar missile routes are near
  straight lines in this view. It reaches from the pole to about 28°N.
- **Data.** Natural Earth's 1:110m land polygons (public domain). A
  host tool reduces them to the region shown and writes a small data
  file onto the disk image. The game projects it at runtime for the
  current terminal size, once per size, and keeps the character grid.
- **Drawing.** Coast cells, land fill and sea in plain characters;
  real region labels (USA, CANADA, ALASKA, GREENLAND, UK, USSR,
  MOSCOW); a faint rim. Events (a flash, a track) are drawn on top,
  bold where the console supports it.
- **What it shows.** The same evidence as the reports, placed in
  space, and nothing more. The reports alone are enough to play.
- **Sectors.** Report sector names ("N-4") are a grid over this map,
  invented, not real installations.

A throwaway sample at 64×30 and 44×20, from hand-made coastlines, was
shown during design; it looks the same with real data, only sharper.

## The engine

Everything is one model, so later modes add data and a role, not
machinery.

- **Channel:** a source of reports (a satellite, a radar, the weather
  service, the line to command). A channel reports trits over time, or
  falls silent.
- **Incident type:** a hand-written data file. It names the cause (for
  example sunlight on high cloud, a sensor fault, an exercise, a real
  launch), the truth, which channels report what and when, how queries
  are answered, and which parts vary (sector, timing, noise, which
  satellite).
- **Shift:** picks incident types for the chosen length from a seeded
  random source (randomd by default; a fixed seed for tests and demos),
  places them in the night, and fills in the varying parts.
- **Role:** what the player sees, what they can do, and what counts as
  a correct call. The first version has one role, the duty officer.

Links to command are channels too, so a silent line is simply a
channel that stops reporting. That is what story mode needs.

## Approaches considered

**Incidents.**

1. Hand-written incident types with random variation. **Chosen.**
   Plausible because a person wrote each one, and replays differ.
2. Fully simulated sensors with incidents emerging from the simulation:
   endless variety, but much of it reads as nonsense, and making it
   feel true takes far more tuning.
3. Fixed scripts: easy to write and test, but played once.

**Map.**

1. Projected at runtime from a coastline file. **Chosen,** fed from
   Natural Earth. Fits any terminal size; one source of truth.
2. Pre-drawn character maps at fixed sizes: crisper by hand, but only
   at the sizes drawn, and each one redrawn by hand on any change.

## Later

- **Dead Hand.** A second role on the same engine: the automated
  retaliation system, judging whether command's silence means it was
  destroyed or just a broken line. Its own entry point and scoring.
  Brainstormed separately.
- **Story mode.** A run of watches where the two roles meet: one night
  the post's own line to command goes dead. Brainstormed separately.

## Calls made in review

These were settled while the design was checked, as the designer's
calls; the owner may overturn any of them.

- **Where it lives.** A program in `bin/`, and its map and incident
  files on the standard disk image. The site's Try page gets it the way
  it gets every change: by moving its trylobite pin and rebuilding the
  image. Building Tryst programs into the image is part of the
  roadmap's Tryst milestone, not of this game.
- **Incident files hold data, not logic.** Fields only: channels,
  timings, trits, query answers, and the ranges that vary. A trit is
  what a channel reports, not the truth: a false alarm may carry firm
  +1 evidence on one channel (as in 1983), and the author decides how
  conclusive each incident looks. Noise is declared per field (which
  values a report may take), not generated freely.
- **Who writes the incidents.** The builder drafts the starting set in
  English; the owner reviews them for plausibility and tone before
  they ship.
- **Balance is checked by machine as well as by play.** The engine runs
  without a terminal (a seed and a script of key presses in, the
  shift's judgements out). Tests over many seeds show that "always
  dismiss" and "always escalate" both do worse than reading the
  evidence. This keeps the engine separate from the screen, which
  Dead Hand needs anyway.
- **Threads and the console.** One thread reads keys and hands them to
  the game; the game owns the clock and the screen. If a read blocked
  on the console cannot be ended at shift end, the game ends by exiting
  the process after restoring the console. This is a risk to prove
  first when Tryst's threads exist.

## Left to the builder

- The command's name (`dozor`, Russian for a watch or patrol, is a
  proposal) and its flag spelling.
- The incident file format, as long as it can say everything under
  The engine.
- Exact layout at each size, within the rules above.
- The number and content of incident types for the first version; a
  starting set of about eight, one of them a real launch.
