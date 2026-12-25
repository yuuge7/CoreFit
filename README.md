# CoreFit

Personal, offline-first fitness tracker for Android. No accounts, no cloud,
no analytics — every byte stays on the device.

## Features

- **Activity profiles**: Walking, Running, Cycling, Hiking.
- **Live GPS tracking** on an OpenStreetMap map (`flutter_map`, no API keys)
  with pause/resume. Distance and time only accumulate while actually
  recording — pause models a structural gap, not a UI flag.
- **Indoor mode** for treadmills and stationary bikes: times the workout
  without GPS or location permission. Enter the distance from the machine when
  saving (the time can be corrected too); pace, stats, challenges and gear then
  work as usual.
- **Auto-pause** (on by default, outdoor only): standing still for 90 seconds ends the
  segment at the moment the stop began and resumes when you walk off, so a
  forgotten pause at a shop doesn't touch your stats. A lost GPS signal in a
  tunnel is recognised and still counts.
- **Battery-aware recording**: per-activity distance filters, GPS fully off
  while paused, and background tracking via geolocator's Android foreground
  service (exists only while recording).
- **Post-activity save screen**: activity type, title, notes, perceived
  exertion (1–10), and any number of gear items (e.g. two backpacks). Saved
  activities can be edited later from their detail screen (same fields; the
  GPS track is never modified).
- **Zoomable route maps**: pinch, drag, double-tap or +/− buttons on the
  activity detail map, with fit-to-route and a full-screen view.
- **Stats tab** (`fl_chart`): monthly and yearly views with Previous/Next
  navigation through past periods, filterable by activity type.
- **Challenges**: weekly/monthly/yearly goals over distance, moving time, or
  activity count. Built-in defaults plus fully custom ones. Progress is always
  derived from activity history, never stored, so it can't desync.
- **Gear tracking** with lifetime distance per item. Every item used on an
  activity is credited with its full distance.
- **Interrupted recordings are recovered**: if Android kills the app
  mid-workout, the next launch opens the save screen with what was recorded.
- **Health Connect sync** (`health` package): completed workouts are written
  as exercise sessions. Write-only, opt-in.
- **Data ownership**: one-file JSON export/import of the entire database via
  the system file dialog. Android's cloud backup is switched off, so export
  before moving to another phone.

## Architecture

```
lib/
├── models/        # Pure Dart, JSON-serializable. No Flutter imports.
├── services/      # Singletons: database (Hive CE), tracking, health, export.
├── screens/       # UI. One file per screen.
├── widgets/       # UI pieces shared across screens (route map, refresh mixin).
└── utils/         # Geo math, formatting, activity-type UI mapping.
```

Storage is Hive CE with records stored as JSON strings — the on-disk format
is the export format. Full activities (GPS tracks) live in a lazy box;
a lightweight summary index box serves all list/stats/challenge queries, so
historical scans never load track points.

## Build

```sh
flutter pub get
flutter build apk --release
```

Requires Android 8.0+ (API 26, Health Connect floor).

## Testing

```sh
flutter test
```
