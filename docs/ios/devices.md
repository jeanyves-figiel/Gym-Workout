# Watch, widgets and other devices

## Targets and identifiers

| Target | Bundle id | Folder |
|---|---|---|
| iPhone app | `Com.app.MonkeyWorkout` (`.dev` in Debug) | `ios/MonkeyWorkout` |
| Widget extension (Home / Lock Screen widgets, Live Activity) | `….LiveActivity` | `ios/MonkeyWorkoutWidgets`, `ios/HomeWidgets`, `ios/Shared` |
| Watch app | `….watchkitapp` | `ios/MonkeyWorkoutWatch`, `ios/WatchShared` |
| Watch complications | `….watchkitapp.Complications` | `ios/MonkeyWorkoutWatchComplications` |
| Garmin app | Connect IQ | `garmin/` |

**App Group** `group.<app bundle id>` (`APP_GROUP` in `ios/Config/*.xcconfig`) is shared by the app, the widget extension, the Watch app and the complications. It carries the widget snapshot, the water queue and the Watch complication snapshot ([on-device-data.md](on-device-data.md)).

## Apple Watch app

```mermaid
sequenceDiagram
  participant P as iPhone (WatchSync)
  participant W as Watch (WatchStore)
  participant H as HealthKit
  P->>W: applicationContext: snapshot (plan, next session, level, water, style)
  P->>W: start prompt when a workout starts on the phone
  W->>H: workout session (heart rate, calories)
  W-->>P: live heart rate, lift sensor state, commands (next, pause)
  W-->>P: logged sets and finished workouts (queued while the phone is away)
  P->>P: records workout, syncs to API
  W->>W: sport sessions alone → POST /v1/watch/sports (X-Watch-Key)
```

- **Home** (`HomeStyles`, `BrowseViews`): three styles (Coach, Deck, Rings), picked on the phone or the Watch, latest wins. Next session, week, readiness, water.
- **Player** (`PlayerViews`, `WatchPlayer`, `WorkoutManager`): runs a session from the phone's plan or mirrors / remote-controls the iPhone player; rest overlay, effort grid, set logging. **Bike rides** (#623, `BikeSensors`, `BikePower` in the LiftSensor package): Road bike / MTB connect paired Bluetooth power meters (0x1818), cadence sensors (0x1816) and heart-rate straps (0x180D) over CoreBluetooth; **Sensors** (before the start and as a ride page) pairs them and shows battery (0x180F). With a power meter the ride screen is the **power player**: zone tile (Coggan 7 zones from FTP), watts, 3″ average, cadence, strap heart rate. **FTP test · 45′**: 15′ warm-up, 20′ all out, 10′ easy; 95 % of the 20′ average becomes the FTP (event `bikeFTP` to the iPhone; FTP back in the snapshot). **Gym buddy pings** (#626 B, `BuddyPingView`): `WBuddyPing` from the iPhone shows over any screen: a buddy's finished set with 🔥 🍌 🦍 to cheer back (`WatchEvent.buddyCheer`, posted by the iPhone) or a cheer for you, with a haptic. Cool-down blocks are **guided** (`WBlock.guided`, #619): each stretch's timer starts on its own, per-side holds run left then right with a haptic at the switch, the next stretch follows with a start haptic; the block chip reads "Cool-down · 2 of 4". Done screen asks effort (Digital Crown, saved on the Health workout) and mood (saved as a State of Mind).
- **Phone start** (`PhoneStartViews`): when the phone starts a workout the Watch is woken and offers to track it.
- **Lift sensor** (`LiftTracker`, `LiftViews`): rep counting from Core Motion, strap prompt, test rep and practice mode, auto-log banner.
- **Sports** (`SportTracker`, `SportViews`) and **Hyrox** (`HyroxTracker`, `HyroxViews`): tracked on the Watch, uploaded directly or via the phone.
- **Ski / snowboard lift vs run** (#1129, `SlopeDetector` in the LiftSensor package): barometric altitude (`CMAltimeter` relative altitude, ~1 m, also in Saver mode; GPS altitude when the Watch has none) fitted as vertical speed over 30 s. Lift = climb ≥ 0.35 m/s and 8 m held 25 s; riding = descent ≤ −0.4 m/s held 8 s and 12 m under the lift top; still (queue, strap-in, break) = flat and < 4 km/h held 25 s, counted as neither. Switches are dated back to when the trend began. A run counts at the next lift (or End) with ≥ 30 m drop. Vertical up/down and top speed (never on a lift) come from it. Lift rides are saved as Health segments with metadata `MonkeyWorkoutPart = lift`; the iPhone (`HealthManager.track` → `SportTrack.lifts`) splits runs and the day bar by them instead of guessing from GPS altitude. With Motion access refused, a barometer error or no first reading within 15 s, GPS altitude counts climb, vertical and lifts from the level reached so far, and the barometer goes on from there if it comes back (#1179). A run's drop counts from the top of its lift (#1178). Which altitude feeds the detector is `AltitudeFeed` (LiftSensor, #1140): readings are dated when taken (wrist-down batches arrive late), sparse ones (every 10–20 s) are fitted over 60 s, GPS altitude on the barometer's curve stands in only after 25 s without a reading, late readings older than the stand-in are dropped and the barometer's curve then carries on from the GPS level (no jump). `AltitudeFeedTests` replays a 3-lap day in 360 delivery patterns (batches 1–120 s, a reading every 1–15 s, GPS every 2–4 s with drifting ±3–8 m error): 3 runs and 3 lifts in every one. The iPhone live page drops its 3D map while the app is in the background.
- **Piste map** (#1132, design C): the ski session page and the live page draw the day on Apple Maps (terrain); **Map | Pistes** adds the resort's pistes (blue / red / black / orange off-piste) and named lifts from OpenStreetMap. Asked once (`pisteMapOK`); the app sends only the box around the day (`PisteMap.box`, 500 m margin) to `GET /v1/me/pistes`, which fetches 0.1° tiles from Overpass and caches them 7 days. Runs show their piste (`PisteMap.piste(for:in:)`, ≥ half the run within 40 m) and the run list adds the lifts taken (Watch lift segments matched by their ends, `PisteMap.lift`). `PisteMapViews.swift`, `PisteMap.swift`. **Trails** (#1133): the same switch (named Trails) on XC ski (nordic pistes), hike / trail run / mountaineering (paths by SAC scale T1 yellow, T2–T3 red, T4–T6 blue) and MTB (`mtb:scale` S0–S1 green, S2 blue, S3 red, S4+ black) via `kind=nordic|hike|mtb` (`Sport.trailKind`); the session page lists the trails used with km and the hardest (`PisteMap.usage`, `TrailsUsedCard`). Road bike, run and indoor sports keep Apple Maps only.
- **Riding style** (#1146, `RideStyleDetector` in LiftSensor, fed by `ImpactTracker.startRide`): batched device motion thinned to ~50 Hz, only while `SlopeDetector` says ride and speed > 8 km/h. Turn = yaw rate about gravity (low-passed 0.4 s) swinging past ±0.9 rad/s; jump = total acceleration < 0.35 g held 0.25–3 s; smoothness = 100·e^(−jerk/18) per 30 s. Saved at finish as workout metadata (seconds from start): `MonkeyWorkoutTurns` "12 15 …", `MonkeyWorkoutJumps` "120:0.6 …", `MonkeyWorkoutSmooth` "30:82 …"; the iPhone reads them with `HealthManager.skiExtras` → `SportTrack.style`.
- **Ski day page** (#1141, `SkiDayViews.swift`, engine `SkiDay.swift`): `SkiDay(track:maxHR:)` splits the day into runs (`RunInsight`: HR avg / max, steepest degrees from 40 m grades, turns, jumps, smoothness), lifts (`LiftInsight`: ≥ 60 s and 20 m, HR at the bottom vs lowest = recovery) and breaks ≥ 5 min (`timeline`), HR zones 1–5 (% of max HR: age via 208 − 0.7 × age, else the day's highest), fatigue (last third of runs vs first: speed % and HR) and Coach `notes()`. Season (`SkiSeason`, 1 July–30 June) from `SkiSeasonStore` (`ski-days.json` in Application Support, one `SkiDaySummary` per day built once from Health; resort from `CLGeocoder` at the day's lowest point; piste labels added when the piste map is on). Weather (#1147): `SkiWeather.fetch` asks WeatherKit (`WeatherService.shared`, `.daily` for that day, history from Aug 2021) at the day's lowest point once, cached in `ski-weather.json`; the header shows it with the Apple Weather mark + legal link (`WeatherAttributionStore`). Needs the `com.apple.developer.weatherkit` entitlement (App ID capability, portal only: the App Store Connect API has no WeatherKit capability type). Story card: `MKMapSnapshotter` hybrid snapshot with the track drawn, as the `StoryPoster` photo.
- **Wrist down** (#1128, W1): any sport page turns into one grey value on black (vertical, km, sends, swings or bpm) with the state line and clock, redrawn once a minute (`SportTrackView.dimFace`, `isLuminanceReduced`).
- **Sport live on iPhone** (#1130, A + B): sport sessions (not climbing, which has its own sync) mirror their workout session to the iPhone and send `WSportLive` (sport, state, runs, vertical, km, speed, top, last run, ride/lift time, heart rate, ≤ 60-point trail) every 10 s at most and at once on a lift / run change, pause and End. iPhone: `SportLiveBanner` on Train → `SportLiveView` (state pill, last run, tiles, trail, **End & save on Watch** = `WCommand.finish`), and a Live Activity (`SportActivityAttributes`, widget `SportLiveActivity`: lock screen + Dynamic Island, summary kept 30 min after End). iOS may refuse a Live Activity from the background; it is retried on each update and when the app comes to the front.
- **Climbing live** (`TrackedSport.climbing`, `ClimbWatchPage`, #829 A): opens on the goes: sends, heart rate, rest, the grade on the Crown, **Sent · Fell**, **Flash · Undo**. Started from the iPhone (`WSportStart` climbing + `WatchSnapshot.climbLive`) or Track a sport. Each change goes to the phone as `WatchEvent.climbLive`, the phone's as `WatchKeys.climbLive` messages (queued when the session ends); ending on either side ends both, the Watch saves the Health workout. Heart rate to the phone every 10 s.
- **Compass** (#617): hike, mountaineering and trail run get a compass page where the Watch has a magnetometer: heading (the magnetometer only runs while the page is on screen), **Mark waypoint**, an arrow and distance to the chosen waypoint (tap for the next one) and back to the start.
- **Wrist Coach** (`WristCoach`, #608 C): during a rest the Watch answers the question you'd ask from the sets just logged: failed twice → "Too heavy? Drop to 77.5 kg", 4+ in reserve twice → "Too light? Go to …", failed once → stop one rep short. **Apply** sets the weight of the remaining sets. Rules on the Watch, no iPhone needed.
- **Swing counter** (#611 B, `ImpactTracker`, `SportViews`): padel, tennis and golf open on forehand / backhand / smash tiles with the top swing speed, from the batched device motion (200 Hz, `CMBatchedSensorManager`, only inside a workout session). Counts saved in the Health workout's metadata (`MonkeyWorkoutSwings`). Lift sets show a **rep speed graph** (#611 A, `RepBars`): bar height = rep speed against the fastest, red past the velocity-loss limit.
- **Timers** (#622, `WodTracker`, `WodViews`): Tabata, EMOM, AMRAP, For time and boxing Rounds (`WodTimer` in `LiftSensor`, shared with the iPhone) plus timers saved on the iPhone (`snapshot.wods`). Runs in a boxing / HIIT workout session: bell, 10″ clap, 3-2-1 ticks as haptics, punches per round from the 800 Hz accelerometer (`PunchCounter`), double tap pauses (`handGestureShortcut`). **Big screen remote** (`TimerRemoteView`): while the iPhone shows a timer full screen, the Watch shows Start / Pause that double tap presses (`wodRemote` / `wodCommand` messages).
- **HIIT** (#693, `HiitViews`: `HiitMirror`, `HiitRemoteView`): while the iPhone plays a HIIT session, the big screen remote carries `WHiitLive` (phase, move, round, clock end, colours) and the Watch shows the step full screen in the phase colour with heart rate; double tap pauses (`wodCommand`). With the Watch app open it runs a HIIT workout session, sends heart rate every 10″ (`heartRate`) and saves the workout to Health when the iPhone logs it (`done`), else discards it; the iPhone then skips its own Health save.
- **Swim** (#615, #624, `SwimTracker`, `SwimViews`): today's swim from the iPhone's plan or gym-day block (`snapshot.swim`), pool 25 / 50 m, open water, snorkel (Ultra, depth). Water Lock at the start. Pool: laps (Health lap events), stroke, pace per 100 m, SWOLF; with a swim workout the send-off clock buzzes every start (`SwimWorkout.clock`). Open water: GPS route, water temperature, buddy alert on the iPhone (`WSwimBuddy` via `transferUserInfo`, local notification `swim-buddy` after the set minutes, cancelled at the end). Depth (`CMWaterSubmersionManager`): depth, max depth, time under water; Apple Watch Ultra, up to 6 m; Watch App ID has Apple's **Shallow Depth and Pressure** capability (#634), entitlement `com.apple.developer.submerged-shallow-depth-and-pressure`, `MWDepth: true` (set false to hide the Snorkel option).
- **Action button** (Ultra, `ActionButton`): start next up, next, pause, resume as App Intents.
- **Double tap** (watchOS 11): presses the one lime button on screen, marked with a small hand (`LimeButton(pinch:)`, `View.pinch(_:)`, `PinchMark`): log set / start / next on the player, Skip during rest, the iPhone-run player's main button, LAP in sports, DONE in Hyrox. The Crown sets the reps before the pinch.
- **Mirroring** (`WorkoutManager.sendMirror`, iPhone `MirroredWorkout`): every Watch workout session mirrors to the iPhone (`startMirroringToCompanionDevice`). A workout run on the Watch sends its player state (`WMirrorState`) and the iPhone shows it in the **twin player** (`TwinPlayerView`, banner `WatchLiveBanner` on Train); twin presses come back as `WCommand`s (`mirrorCommand`). The iPhone's mirrored session (HealthKit wakes the app through `workoutSessionMirroringStartHandler`; no iOS background mode, App Store rejects `workout-processing` on iPhone) also keeps an iPhone-run workout tracked by the Watch answering it with the phone locked. **Move to Watch** in the player's workout map wakes the Watch to take the workout over.
- **Heart-rate zones** (`ZoneTracker`, #609): sport, run and Hyrox screens show five square **zone tiles** (current zone wide and lit) with a buzz on zone change. A **target zone** (picked before a sport, or a planned run's) adds the **target lock**: the screen washes orange (too high) or blue (too low) with "Slow down ↓ 10 bpm". Zones come from the iPhone (`WatchSnapshot.zones`: Apple Health's five zones on iOS 27, else age + resting heart rate). On watchOS 27 the builder gets our zones as a custom configuration when Health has none (`AppleZones.prepare`: `zoneConfiguration(for:)` / `setCustomZoneConfiguration(_:for:)` before `beginCollection`) and Apple's zone changes drive the tiles (`HKLiveWorkoutBuilderDelegate.workoutBuilder(_:didUpdateWorkoutZone:)`); before that the zone comes from each heart-rate reading.
- **Run player** (`SportTracker.run`, `SportTrackView.runDashboard`, #618 B): a planned run (`WRun`, sent with `WSportStart.run` or as `WatchSnapshot.run`, top row of Track a sport) shows each step as a big block: REP 3 OF 6 · 400 M, pace now vs target (✓ within 8 s/km), metres or time left, zone tiles, **NEXT** to skip. Steps move on by distance or time, each one a Health segment, with a buzz and a spoken cue (`AVSpeechSynthesizer`: "Rep 3 of 6. 400 metres at 4 30 a kilometre").
- Data: `snapshot.json` in the Watch container + App Group snapshot for complications.

### Sips and meals (#1087, `IntakeRecorder.swift`)

When the phone's snapshot has `intake` (sips or meals on), the Watch keeps `CMSensorRecorder.recordAccelerometer` running (12 h requests, renewed under 4 h left) and asks for a background refresh about hourly (`WatchAppDelegate.handle(_:)`; Watch Connectivity tasks complete after 5 s, snapshot tasks at once). Each refresh or app open reads up to 3 h of recorded motion (4 min behind now), runs `IntakeGestures.detect` / `.meals` with the wrist and crown side, and sends `WIntakeBatch` with `transferUserInfo` (`WatchKeys.intake`). Only times and confidences leave the Watch.

### Mind and Calm (#834, `MindViews.swift`, `CalmTracker.swift`)

Home row **Check in** (before today's check-in) / **Mind** (score) opens `WatchMindView`: `WatchCheckIn` (five mood squares + Later; `WatchStore.checkIn` marks `snapshot.mind` and sends `WatchEvent.mindCheckIn`, the iPhone saves it to `MindStore` and Health), then `MindCard` (score, level, 7-day bars), Coach's pick button and every Calm session (`CalmRow`). The iPhone flattens the engine into `WMind` / `WBreath` (`AppModel.watchMind`). `CalmTracker` plays a `WBreath` (`WBreath.at` mirrors `Breath.at`): a haptic per phase (`.directionUp` on the breath in, `.click` otherwise), a mind & body `HKWorkoutSession` only for live heart rate and the screen (discarded at the end), tap / double tap pauses, End on the second page. `CalmRunView` square + phase + ♥ + time left; `CalmSummaryView` minutes, heart rate start → end, Mind +1/min (max 5). A minute or more sends `WatchEvent.mindSession`; the iPhone saves the session and writes mindful minutes. Demo screens `mind-checkin`, `mind`, `calm-breathe`, `calm-done`.

### Complications (`MonkeyWorkoutWatchComplications`)

Next workout, Weekly goal, Streak, Week strip, Readiness, Top lift, Last workout, Water, and **My stat** (configurable). All watch families; read from the shared snapshot.

**Smart Stack** (`SmartStack.swift`, rectangular): five moment cards that rise on their own. **Gym time**: from 30′ before the usual training time (mean start of recent workouts) to an hour after on a training day, and at the home gym (`snapshot.gym`, 150 m region). **Rest day**: 7:00–10:00, easy day + water pace. **After workout**: the hour after the last workout, recap + protein. **Morning check-in** (#834): 7:00–10:00 until the Mind check-in is done today (then the score and Coach's pick), **Wind down**: 21:00–23:00, 4-7-8 with the score and calm minutes this week; both need `snapshot.mind` and open the Mind screen (`widgetURL monkeyworkout://mind` → `WatchRootView.onOpenURL`). Relevance from entry scores (`TimelineEntryRelevance`) and `RelevantIntentManager` (date windows, gym region), refreshed with every timeline.

## iPhone widgets (`MonkeyWorkoutWidgets`, `HomeWidgets`)

- **MonkeyWorkout widget** (configurable, App Intent): Next up, This week, Streak, Readiness, Level + XP, Top lifts, Last workout, Volume, Climbing, Fuel, Week dashboard. Families: small, medium, large, Lock Screen circular, rectangular, inline. **Start** opens today's session in the player (`monkeyworkout://start/<id>`), another day says Open.
- **Water widget**: small, medium, Lock Screen circular and rectangular; **+1** counts a glass without opening the app (`AddWaterIntent`); glasses wait in the App Group `WaterQueue` until the app is active.
- Data written by `HomeWidgetSync` to `home-widgets.json` in the App Group; timelines reloaded on changes.
- **Controls** (`Controls.swift`, iOS 18): Start today (`monkeyworkout://today`), Smart next (`monkeyworkout://next`: the player's main step during a workout, else start today), +1 glass (`AddWaterIntent`), Just ate (`monkeyworkout://justate`). For Control Center, the Lock Screen and the iPhone Action button.

## Siri, Shortcuts and Spotlight (`App/SiriIntents.swift`)

- `MonkeyShortcuts` (the app's only `AppShortcutsProvider`): Start today, Log set ("log 8 at 80", `LogSetByVoiceIntent` → `workoutVoiceLog` → player), Add water, Just ate, Best lift (`BestLiftIntent`, answer card), Ask Coach.
- `ExerciseEntity` (`IndexedEntity`): catalog and own exercises; main lifts indexed in Spotlight at launch. The exercise page shares its entity with Siri (`NSUserActivity.appEntityIdentifier`, iOS 18.2) so "my best on this" works there.
- Intents reach the app's `AppModel` through `AppDependencyManager` (`MonkeyWorkoutApp.init`).

## Live Activity (`WorkoutLiveActivity`, `Shared/WorkoutActivity`)

Started by the player: Lock Screen and Dynamic Island show the exercise, set ("Set 2 of 4"), load ("82.5 kg × 8"), rest countdown and what's next, tinted by block. When the coming set is logged by kg × reps, effort tiles log it from the Lock Screen.

On the Apple Watch Smart Stack (`supplementalActivityFamilies([.small])`, `SmallCard`): the set with **Log ✓** (`MainActionIntent`), the rest ring (tap skips) while resting, the summary once done.

## TV: AirPlay and HDMI (`Views/Plan/TVPlayer.swift`, #724)

- `AppDelegate.application(_:configurationForConnecting:options:)` gives the `.windowExternalDisplayNonInteractive` role `TVSceneDelegate`; every other scene stays SwiftUI's.
- An external screen (Screen Mirroring to an Apple TV or AirPlay TV, or an HDMI adapter) gets its own 16:9 layout instead of the mirrored phone. The phone stays the remote.
- `WorkoutPlayerView.updateLive()` publishes `TVLive` to `TVCast.shared.live` (nil when the player closes). `TVScreen` shows `TVPlayerView` (design mix B + A: full-screen movement, rest/work timer, SET · KG · REPS tiles, heart rate, time, %, one Up next bar) or `TVIdleView`.
- Sizes scale from the screen height (`u = height / 100`). Demo screen `tv-player` draws the layout at 16:9 on the phone.
- Cast button (`CastButton`, `CastSheet`, #1008): two cards, each tappable as a whole. **Chromecast** opens a menu of the TVs found (ticked while casting, *Stop casting*); **AirPlay** opens the system picker (kept out of sight, `AirPlayPicker.Opener`) once the video plays.
  - **Chromecast = our receiver** (#1008): `CastSession` launches the Custom Receiver `E195DE34` (Google Cast console, URL `https://<api host>/cast/receiver`, backend `src/routes/cast.ts`; OTA value `castReceiverAppId` overrides, empty = video fallback below). The phone sends JSON on `urn:x-cast:cloud.monkeygrade.workout`: `{type:"state", live:{…}}` on every `TVLive` change (`TVCast.publish`, `TVReceiverMessage.state`: timers as seconds left, the TV counts down) and `{type:"play", exerciseId, pieces:[[startFrame, frames, seconds]…]}` on a new exercise (3 reps) or set (2 reps), the same tempo as `ExerciseMotionView`. The TV draws the layout in HTML (vh = `u`) and plays `/cast/motion/motion-<id>.mp4` (the bundled light clips, copied into the API image by `deploy-staging.yml`) through a WebGL mask: 60 fps, ~0.1 s behind. Unpublished receiver: only Chromecasts registered by serial in the console load it.
  - Video fallback (no receiver App ID) and AirPlay: `TVStreamer` hosts `TVScreen` in a 1280×720 window behind the app, draws it 15 times a second (`drawHierarchy`) into an `AVAssetWriter` (`.mpeg4AppleHLS`, 0.5 s segments, newest 2 s listed); `TVStreamServer` serves `live.m3u8`, `init.mp4`, `seg<n>.m4s` on the Wi-Fi (`en0`) address. Chromecast without receiver: Default Media Receiver `CC1AD845`, `LOAD` once 3 segments exist.
  - `AirPlayStream`: audio session `.playback` / `.moviePlayback` / `.longFormVideo` (the coach's voice leaves it alone, `holdsSession`), `AVPlayer` on the stream; the picker opens only once it plays (TV took only the sound before, #1008). An AirPlay route without picture after 4 s sets `soundOnly`: the sheet points to Screen Mirroring. The player starts 1 s from live (`configuredTimeOffsetFromLive`) and seeks back when more than 2 s behind (`keepLive`). Closing the workout calls `TVCast.endCasting()`: AirPlay ends (empty player, `.ambient` session back) and the Chromecast stops. A TV that refuses our receiver (`LAUNCH_ERROR`, or no answer in 8 s) falls back to the video in the Default Media Receiver.
  - Stream needs the app in the foreground; about 1.5-2 s behind the phone. Screen Mirroring (scene above) and the Chromecast receiver have no visible delay.

## Garmin

Connect IQ app for Forerunner 255/265/955/965, fēnix 7, epix 2, Venu 3, vívoactive 5 (`garmin/`, CI `garmin.yml`).

```mermaid
sequenceDiagram
  participant G as Garmin watch
  participant S as API
  participant P as iPhone app
  G->>S: POST /v1/garmin/pair → token + 6-letter code
  G->>G: shows the code
  P->>S: POST /v1/me/garmin/claim {code} (Settings › Watches › Garmin watch)
  P->>S: PUT /v1/me/garmin/snapshot (next session, water)
  G->>S: GET /v1/garmin/snapshot (X-Garmin-Token)
  G->>S: POST /v1/garmin/events (sets, finished workouts, water)
  P->>S: GET /v1/me/garmin/inbox → record → POST /inbox/ack
```

The watch talks to the server through the Garmin Connect phone app; it records a Garmin strength activity that Garmin Connect writes to Apple Health. `GarminSync` records the events like Apple Watch events (no second Health workout).

## Other watches (Polar, Coros, Suunto, Garmin without the app…)

Gym workouts another app writes to Apple Health (strength, functional, HIIT, core) on a planned session's day appear on Train as **Found in Health · <watch>** with length, heart rate and calories: **Mark done** or **Log sets**. Own workouts and ones already in History within 30 minutes are ignored (`HealthSnapshot.recentGym`, `AppModel.healthMatch`).
