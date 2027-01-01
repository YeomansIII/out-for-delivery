# Out for Delivery — Newborn-Care Feature Plan

This document covers the **post-birth newborn-care** features as numbered user stories. It is the companion to `Feature-Plan.md`, which covers the labor / contraction-timing app. Read that document first for personas, conventions, and the existing (shipped) epics 1–6.

Epic numbering continues from `Feature-Plan.md`: shipped labor epics are 1–6; newborn epics begin at 7.

## Conventions specific to this plan

- **Manual entry is first-class.** Unlike the contraction timer (which forbids backfill), newborn events are routinely logged after the fact. Every newborn event type supports adding a past event with a custom time and editing the time/details of any logged event. This overrides the no-backfill rule for these features only.
- **Caregiver attribution.** Because the dataset is shared between caregivers (Epic 13), every logged event records *who* logged it.
- **Status:** **Implemented** (built and compiling), **Planned** (agreed, not yet built), or **Proposed** (placeholder, no agreed stories yet). Individual stories may carry a ✅ (done) or 🚧 (partial) marker.

### Additional persona note

These epics center on the **caregiver** persona (defined in `Feature-Plan.md`) — either parent or another helper caring for the newborn after birth.

---

## Epic 7 — App Modes & Baby Profile — *Implemented*

The foundation for newborn tracking: a baby profile that anchors all newborn data and governs which mode the app is in.

> **Implementation note (2026-06-25):** Built and compiling. New `Baby` SwiftData model (CloudKit-safe) registered in the app's shared store. `RootView` routes between labor mode (`ContentView`) and newborn mode (`NewbornModeView`) based on an `@Observable AppState` (mode + active baby, persisted). `BabyFormView` (create/edit), `BabyManagerView` (list/select/archive), and a shared `ModeMenuButtons` (in both toolbars) complete the flow. Newborn mode is a placeholder dashboard until the event-type epics land. Verified via simulator build (on-device build blocked by an unrelated Xcode signing/account issue).

7.1. ✅ As a caregiver, I want to create a baby profile (name, birth date and time), so that the app has an anchor for all newborn data.

7.2. ✅ As a caregiver, I want creating my first baby profile to switch the app into newborn mode, so that the app naturally transitions from labor tracking to newborn care after birth.

7.3. ✅ As a parent expecting again, I want to switch back to contraction-timer mode once I already have a baby profile, so that I can time labor for a subsequent pregnancy.

7.4. ✅ As a caregiver, I want to toggle freely between labor mode and newborn mode once at least one baby profile exists, so that I can move between timing contractions and tracking my newborn as my needs change.

7.5. ✅ As a caregiver of more than one baby, I want to create multiple baby profiles (e.g. twins or a new sibling), so that each baby's data is tracked separately.

7.6. ✅ As a caregiver with multiple babies, I want to select which baby an event applies to (and see a clear indication of the active baby), so that I never log a feed or diaper against the wrong child. *(Active-baby selection + picker built; per-event baby assignment lands with the event-type epics.)*

7.7. ✅ As a caregiver, I want to edit or archive a baby profile, so that I can fix details or retire a profile I no longer actively track.

7.8. 🚧 As a caregiver, I want all newborn events to belong to a specific baby, so that switching the active baby filters the dashboard, timeline, and logs to that baby. *(Active-baby plumbing in place; takes full effect once Feeds/Diapers/Pump events exist to scope.)*

## Epic 8 — Feed Tracking — *In progress (phased)*

Covers timed nursing and bottle feeds, with "time since last feed" as the headline newborn metric and a resetting **feed-on-demand reminder** as the priority alerting feature.

> **Implementation phasing (2026-06-25):** Building "reminder first." **Phase 1 (in progress)** delivers the minimal feed log needed to drive the reminder — one-tap *Log Feed*, time-since-last, edit/delete (slices of 8.8–8.9) — plus the full feed-on-demand reminder (8.12–8.17) on AlarmKit, with per-baby on/off + interval stored on `Baby`. It also includes a **feed-kind scaffold** (Bottle / Breast / Other on `Feed`), **bottle volume (8.6)** — an optional amount per bottle feed, entered/displayed in an app-wide preferred unit (ml or oz, stored canonically as ml; preference in `AppState`) — and **breast nursing minutes per side (8.2)**, entered manually in the feed editor (left/right minutes on `Feed`). New types: `Feed` model (+ `FeedKind`, `VolumeUnit`), `FeedService`, `FeedReminderManager` (+ shared `FeedReminderMetadata` / `StopFeedReminderIntent`), an AlarmKit countdown widget in the LiveActivity extension, and `FeedSectionView` / `EditFeedView` in the dashboard. **Now built (a later feed phase):** the *live* nursing timer + start/stop haptics (8.1, 8.4, 8.5) and next-side suggestion (8.3) in `NursingTimerView` / `NursingSession`, plus formula vs expressed-breast-milk (8.7) and per-feed notes (8.11). Feeding plan & targets (8.18–8.26) remain deferred as below.

### Nursing (timed)

8.1. ✅ As a caregiver, I want to start and stop a nursing session with a single tap, so that I can time a feed in real time the way the contraction timer works. *(`NursingTimerView` / `NursingSession`; tap a side to start, the running side to pause, reached from the dashboard "Nursing" quick action. Stop & save commits one breast feed.)*

8.2. ✅ As a caregiver, I want to record which side(s) were used (left, right, or both) for a nursing session, so that I can alternate sides and report this to a lactation consultant or pediatrician. *(The live timer records per-side time; the feed editor's manual left/right minute steppers remain for after-the-fact entry.)*

8.3. ✅ As a caregiver, I want the app to suggest which side to start on next based on the last session, so that I don't have to remember which side was used last. *(`NursingSession.suggestedStartSide` highlights the side opposite the heavier one in the last nursing feed.)*

8.4. ✅ As a caregiver, I want a haptic confirmation on start/stop of a nursing session, so that I know the tap registered without watching the screen while holding the baby. *(`.sensoryFeedback(.impact, …)` on every start/switch/pause; `.success` on save.)*

8.5. ✅ As a caregiver, I want a live count-up of the current nursing session's duration, so that I can see how long the baby has been feeding. *(Per-side and total `Text(timerInterval:)` count-ups on `NursingTimerView`.)*

### Bottle

8.6. 🚧 *(Phase 1, in progress)* As a caregiver, I want to log a bottle feed by volume (in my preferred unit, ml or oz), so that I have an accurate record of how much the baby consumed. *(Volume is an optional amount on a bottle-kind feed; unit is an app-wide preference, stored canonically as ml.)*

8.7. ✅ As a caregiver, I want to mark a bottle feed as formula or expressed breast milk, so that I can distinguish the two in my records. *(Built in the improved feed sheet: `BottleContent` on `Feed`, Formula / Breast milk selector in `EditFeedView`.)*

### Shared feed behavior

8.8. As a caregiver, I want to see the time since the last feed (any type), so that I know when the baby is likely due to feed again — the newborn equivalent of the contraction interval.

8.9. As a caregiver, I want to add a past feed with a custom time and edit any logged feed, so that I can record feeds I forgot to log live or correct mistakes.

8.10. As a caregiver, I want each feed to record which caregiver logged it, so that a hand-off partner can see who fed the baby last.

8.11. ✅ As a caregiver, I want to add an optional note to a feed, so that I can capture details like fussiness, spit-up, or latch quality. *(Note field in `EditFeedView`, stored on `Feed.note`.)*

### Feed-on-demand reminder — *Phase 1, in progress* 🚧

This is the priority alerting feature for newborn mode. Rather than a fixed clock schedule, it tracks feeds *on demand*: each logged feed (re)arms a countdown to the next feed, and if the interval lapses without a feed, the app alerts the caregiver — including the ability to wake a sleeping caregiver.

> **Note on the calm ethos.** The labor side of the app is deliberately calm and never alarms (`Feature-Plan.md` Epic 3). The feed-on-demand reminder is a deliberate, scoped exception for newborn care, where going too long without a feed matters clinically. It is still under the caregiver's control: the reminder can be disabled, and its interval adjusted.

8.12. As a caregiver, I want logging a feed to automatically arm a "feed-on-demand" countdown (defaulting to 3 hours) to the next feed, so that I'm reminded if the baby goes too long without feeding.

8.13. As a caregiver, I want logging a new feed before the countdown lapses to reset it to a full interval from the latest feed, so that the reminder always measures time since the most recent feed.

8.14. As a caregiver, I want the reminder — when the interval lapses with no feed logged — to alert me with a time-sensitive, alarm-style alert that can break through silent mode and Focus and wake me (like the Clock app's alarm), so that a sleeping caregiver doesn't miss a feed.

8.15. As a caregiver, I want to adjust the on-demand interval (default 3 hours), so that it matches my baby's feeding needs or my provider's guidance.

8.16. As a caregiver, I want to turn the feed-on-demand reminder on or off, and to snooze or dismiss the alert when it fires, so that I stay in control of when and whether the app alerts me.

8.17. As a caregiver, I want to see the time remaining until the next feed reminder (on the dashboard and feed screen), so that I know at a glance when the next alert will fire.

8.27. As a caregiver, I want an optional "time since last feed" clock on the Lock Screen and in the Dynamic Island that never alerts, so that I can see how long it has been without arming an alarm. *(Built. Opt-in per baby and device-local (`FeedClockActivityManager`, `FeedClockActivityAttributes`, `FeedClockLiveActivity`). It is a separate ActivityKit activity because the AlarmKit countdown activity cannot exist without an alarm. It hides while this device has an armed reminder alarm for the baby, because the alarm's activity shows the same clock.)*

8.28. As a caregiver who shares a baby, I want the app and the Lock Screen to show whose turn it is to feed next, and I want to change who did a feed, so that we take turns fairly even when one of us logs on the other's phone. *(Built. Round robin over everyone who accepted the baby's share (`FeedRotation`): the next turn goes to the member whose last feed is the oldest, and a member who has not fed yet goes first. It shows on Home, in the feed clock (8.27), and in the reminder alarm's countdown. The feed editor has a "Fed by" picker that rewrites the feed's `loggedByID` / `loggedByName`. A solo baby shows no turn. Informational only; it never alerts. No schema change.)*

### Feeding plan & targets — *Deferred (post-initial)*

> **Deferred (2026-06-25):** Provider-prescribed feeding *schedules* and *volume targets* are pushed back past the initial newborn release. The resetting feed-on-demand reminder above covers the core "don't go too long without a feed" need; fixed clock schedules and age-based volume targets are a later enhancement. Stories retained below for when this is brought back into scope.

These let a caregiver record what a lactation consultant or pediatrician recommended, reference it easily, and compare it to what actually happened. All plan values are user-entered guidance, never medical advice from the app (consistent with the disclaimer ethos in `Feature-Plan.md` Epic 6).

8.18. As a caregiver, I want to define a planned feeding schedule as specific clock times (e.g. 8am, 11am, 2pm), so that I can follow a fixed daily schedule my provider recommended.

8.19. As a caregiver, I want to alternatively define the plan as a target interval between feeds (e.g. every 3 hours), so that I can follow an interval-based recommendation instead of fixed times.

8.20. As a caregiver, I want the app to show the next planned feed time, easily referenceable at a glance (on the dashboard and feed screen), so that I always know when the baby is due to feed next.

8.21. As a caregiver, I want the next-feed time derived correctly for whichever plan type I use — the next scheduled clock time, or last-feed-plus-interval — so that the reference stays accurate however my provider phrased it.

8.22. As a caregiver, I want to set expected feed volumes that change by the baby's age (e.g. per day or per week), so that the target reflects how a newborn's intake grows over time as my provider prescribed.

8.23. As a caregiver, I want the app to automatically surface the volume target that applies to my baby's current age, so that I see the right number without recalculating it myself as the baby grows.

8.24. As a caregiver, I want to compare actual intake against the target (per feed and/or daily total), so that I can see whether the baby is meeting the recommended amount. *(Daily total built ahead of the rest of this section. Each baby has an optional daily bottle-intake range (`Baby.dailyIntakeTarget`, stored as `dailyIntakeTargetMin` / `dailyIntakeTargetMax` in canonical ml, 0 = not set), set in Preferences → **Daily feeding target**. When set and Feed is shown on Home, Home shows a fill bar of today's logged bottle amounts against the range, with the exact amount below, within, or above it. Nursing has no amount, so it does not count. The caregiver enters the range; the app never proposes one. Informational only; it never alerts. Insights also has a **Day by day** section (`DailyFeedTotals`): a 14-day bar chart of daily bottle amount, number of feeds, or nursing minutes, with the target range shaded behind the amount bars. Today's bar is lighter because the day isn't over, a day with nothing logged has no bar rather than a zero, "+n" marks nursing feeds on the amount chart, and tapping a bar shows that day's exact numbers. The "What that adds up to" card compares the last 7 finished days with the 7 before, and says how many logged days fell within the target. **See all history** under the chart opens `FeedHistoryView`, the same chart over the whole history, with 2W / 1M / 3M / All. 2W and 1M show a bar per day and scroll sideways. 3M and All show a bar per week, the average per logged day, because daily bars would be too thin. The band is always the baby's *current* target, including behind older bars; changes to the target over time are not kept. Per-feed targets and age-based targets (8.22, 8.23) are still deferred. New attributes: promote the CloudKit schema Dev→Prod before release.)*

8.25. As a caregiver, I want to optionally enable local reminders when a planned feed is due, so that I don't lose track of the schedule during sleep-deprived days. *(Opt-in only; off by default, consistent with the app's calm, no-alarm default.)*

8.26. As a caregiver, I want to edit the feeding plan and volume targets whenever my provider revises them, so that the plan stays current as recommendations change.

## Epic 9 — Pump Tracking — *Implemented (live timer deferred)*

> **Implementation note (2026-06-27):** Built. `Pump` model (left/right/combined ml +
> duration + note), `PumpService`, `EditPumpView` (per-side or combined entry, manual
> duration), and `PumpListView` (recent / add-past / edit / delete). Surfaced on the
> dashboard (last pump + today's expressed total). The live "Time it" session timer
> (9.2) is now built — an inline count-up in `EditPumpView` that fills the minutes field.

Pump sessions only — no milk-inventory/storage tracking in this scope.

9.1. As a caregiver, I want to log a pump session recording the volume expressed per side (left, right, or combined total), so that I can track my pumping output.

9.2. ✅ As a caregiver, I want to record the duration of a pump session (timed live or entered manually), so that I have a complete record of the session. *(Inline "Time it" live count-up in `EditPumpView` fills the minutes field on stop; manual entry still available.)*

9.3. As a caregiver, I want to see the time since my last pump session, so that I can keep a consistent pumping schedule.

9.4. As a caregiver, I want to add a past pump session with a custom time and edit any logged session, so that I can record sessions I forgot to log live or fix mistakes.

9.5. As a caregiver, I want each pump session to record which caregiver logged it, so that attribution is consistent across the shared dataset.

> **Out of scope (proposed, not planned):** milk inventory / storage tracking (fridge & freezer stash, oldest-first usage, bottles drawing down stored milk). Revisit as a future epic if needed.

## Epic 10 — Diaper Tracking — *Implemented*

> **Implementation note (2026-06-27):** Built. `Diaper` model (`DiaperKind` wet/dirty/both,
> `DiaperColor`, `DiaperConsistency`, note), `DiaperService` (today's wet/dirty counts,
> time-since-last), `EditDiaperView` (color swatches + consistency for dirty), and
> `DiaperListView` (recent / add-past / edit / delete). Surfaced on the dashboard
> (last change + today's wet/dirty totals).

The lowest-friction feature; matters clinically in the newborn weeks for confirming adequate intake.

10.1. As a caregiver, I want to log a diaper change as wet, dirty, or both in as few taps as possible, so that logging never interrupts the change itself.

10.2. As a caregiver, I want to optionally record color and consistency for a dirty diaper, so that I can answer pediatrician questions and watch for concerning changes.

10.3. As a caregiver, I want to see the time since the last diaper change and a count of today's wet/dirty diapers, so that I can confirm the baby is getting enough (a common newborn-week check).

10.4. As a caregiver, I want to add a past diaper change with a custom time and edit any logged change, so that I can record changes I forgot to log live or fix mistakes.

10.5. As a caregiver, I want each diaper change to record which caregiver logged it, so that attribution is consistent across the shared dataset.

10.6. As a caregiver, I want to add an optional note to a diaper change, so that I can flag something unusual (e.g. blood, rash).

## Epic 11 — Newborn Dashboard & Timeline — *Implemented (growth tab stubbed)*

> **Implementation note (2026-06-27):** The dashboard (`NewbornModeView` /
> `BabyDashboardView`) is built per design frame 01 — recent feed/diaper/pump tiles
> with time-since (11.1), quick-log buttons (11.2), daily totals (11.6), per-event
> attribution in the logs (11.7), and tap-through to each per-type log for view/edit/
> delete (11.5, per type).
>
> **Update (2026-06-27):** Newborn mode now uses a native iOS 26 Liquid Glass bottom
> nav (design frames 01/07): tabs **Home**, **Timeline**, and **Growth** (a stub until
> Epic 12). The **unified cross-type timeline** is built (`TimelineView.swift` /
> `BabyTimelineView`, design frame 07): all events merged newest-first and grouped by
> day (11.3), type-filter chips All/Feeds/Diapers/Pumps (11.4), tap-to-edit and
> swipe-to-delete via the existing editors/services plus an "Add past" menu for any
> type (11.5), and per-entry caregiver attribution (11.7). The design's **Family** tab
> is deferred (stays in the More menu); growth (mentioned in 11.3) lands with Epic 12.

The home screen of newborn mode, tying every feature together.

> **Implementation note (2027-01-01):** Home was simplified so every log button fits on the first screen. The recent tiles, log buttons, daily-totals row, turn card, and name header became one `ActivityTile` per activity: the time since the last one, a short detail, and a round log button, with the history behind the tile. Today's wet/dirty counts and pumped total are in their tiles, and the number of feeds is in Insights. The "Next up" card keeps the next event and the day strip; the full list, the reason the plan changed, and the nap advice are in the Schedule tab.

11.1. As a caregiver, I want a dashboard summarizing the most recent activity (e.g. last feed, last diaper, last pump and how long ago each was), so that I can assess the baby's status at a glance.

11.2. As a caregiver, I want quick-action buttons on the dashboard to start a feed, log a diaper, or log a pump, so that I can record common events without digging through menus.

11.3. ✅ As a caregiver, I want a unified chronological timeline of all events (feeds, diapers, pumps, growth) for the active baby, so that I can review the day's history in one place. *(Feeds/diapers/pumps merged, newest-first, grouped by day. Growth events join when Epic 12 lands.)*

11.4. ✅ As a caregiver, I want to filter the timeline by event type, so that I can focus on, say, just feeds when reviewing patterns.

11.5. ✅ As a caregiver, I want to tap any timeline entry to view, edit, or delete it, so that the timeline is also where I correct records. *(Tap to edit via the per-type editor; swipe to delete.)*

11.6. As a caregiver, I want at-a-glance daily totals (feeds, diapers, pump volume), so that I have the summary figures pediatricians often ask for.

11.7. ✅ As a caregiver, I want each timeline entry to show which caregiver logged it, so that hand-offs between caregivers are clear. *(Each entry shows the "logged by" attribution via `LoggedByLabel`.)*

## Epic 12 — Growth Tracking — *Planned*

Periodic measurements tracked against pediatric visits.

12.1. As a caregiver, I want to record the baby's weight and length on a given date, so that I can track growth over time.

12.2. As a caregiver, I want to optionally record head circumference, so that I capture the full set of measurements pediatricians take.

12.3. As a caregiver, I want to view my baby's measurements over time as a simple chart, so that I can see the growth trend at a glance.

12.4. As a caregiver, I want to choose my preferred units (kg/g or lb/oz; cm or in), so that measurements match what my provider uses.

12.5. As a caregiver, I want to edit or delete a recorded measurement, so that I can correct entry mistakes.

12.6. As a caregiver, I want to optionally tag a measurement as taken at a pediatric visit, so that I can distinguish official measurements from at-home ones.

## Epic 13 — Multi-Caregiver Shared Sync — *Implemented (on-device verification pending)*

Sharing data across multiple caregivers' separate iCloud accounts. This is an architectural shift from the labor app's private-only sync (see `Feature-Plan.md` Epic 5).

> **Implementation note (2026-07-01):** Built and wired. The persistence stack was migrated from SwiftData to `NSPersistentCloudKitContainer` (`PersistenceController.swift`) with dual private / `.shared` stores, history tracking, and remote-change merge (local-only fallback preserved). Sharing is **per-record**, not a single household anchor: each `Baby` is its own `CKShare` root (feeds/diapers/pumps cascade as children) and a new `LaborLog` is the share root for contractions. Invite uses `ShareLink` + `CKShareItem` (`SharingManager`); accept runs through `AppDelegate` / `SceneDelegate` into `acceptShareInvitations(into:)`. `FamilyView` lists shareable records and `RecordShareView` shows the participant roster with Stop Sharing / Leave. Attribution (`loggedByID` / `loggedByName`) is stamped by every service via `CurrentUserIdentity` and shown by `LoggedByLabel`. **Remaining:** two-device / two-account validation on physical devices (the Simulator does not support CloudKit sharing), then Development → Production CloudKit schema promotion.

> **Technical design:** see `Multi-Caregiver-Sharing-Design.md` for the full design, plus `per-record-sharing-migration.md` (the pivot from the original single-`Household` anchor to per-record sharing — the household share delivered empty data to participants due to a CloudKit cross-zone relationship limit) and `Phase-A-Migration-Changeset.md` (the SwiftData → Core Data stack migration). Also covers the generic CSV import/export framework.

13.1. ✅ As a parent, I want to invite my partner or another caregiver to share my baby's data, so that we both log and view events from our own devices. *(`ShareLink` + `CKShareItem`, share entry points in `BabyManagerView` and `ContentView`.)*

13.2. ✅ As a caregiver, I want to accept an invitation to a shared baby and then see and contribute to the same dataset, so that our records stay unified. *(`SceneDelegate` accept flow → `acceptShareInvitations(into: sharedStore)`; `RootView` switches to newborn mode on adopting the first shared baby.)*

13.3. ✅ As a caregiver, I want changes I make to sync to all other caregivers reliably (and work offline, reconciling later), so that the shared record stays consistent without anyone babysitting the sync. *(`NSPersistentCloudKitContainer` with history tracking + remote-change merge; offline changes queue and reconcile on reconnect.)*

13.4. ✅ As a parent, I want to see who has access to my baby's data and revoke access, so that I stay in control of who can see and edit it. *(`FamilyView` overview + `RecordShareView` roster with Stop Sharing / Leave.)*

13.5. ✅ As a caregiver, I want every event attributed to the caregiver who logged it across all devices, so that we can tell who did what during hand-offs. *(`loggedByID` / `loggedByName` on all event types, stamped via `CurrentUserIdentity`, shown by `LoggedByLabel`.)*

13.6. ✅ As a parent, I want the app to keep working with a single caregiver / private sync if I never invite anyone, so that sharing is optional and the app is useful solo. *(Private store + local-only fallback; participant mode is never triggered until a share is adopted.)*

## Epic 16 — Per-Baby Preferences & Quick-Select Presets — *Implemented (diaper defaults deferred)*

Every baby settles into typical volumes, durations, and content, and a caregiver logs the same handful of values over and over. This epic lets each baby profile carry **customizable defaults and quick-select presets** so the common case is one tap, without hunting through steppers. All values are caregiver-defined conveniences, never guidance from the app (consistent with the disclaimer ethos in `Feature-Plan.md` Epic 6).

> **Scope note.** These are per-baby *convenience* settings, distinct from the existing **app-wide** volume unit preference (ml vs oz) stored in `AppState`. Presets speed up entry; they never change what a completed record means. Everything here is optional — with no presets configured, the editors behave exactly as they do today.

> **Implementation note (2026-07-01):** Built. Six per-baby attributes added to the programmatic Core Data model on `Baby` (`bottleVolumePresetsRaw`, `pumpVolumePresetsRaw`, `pumpDurationPresetsRaw` as comma-separated strings; `defaultBottleVolume` ml; `defaultBottleContentRaw`; `defaultFeedKindRaw`) — all optional/defaulted for CloudKit and riding the baby's existing CKShare (16.10). New `BabyPreferences.swift` holds the typed API, the seeded unit-derived fallbacks (16.9), and encode/decode. `EditFeedView` and `EditPumpView` take a `baby:` param and read its presets / pre-fill its defaults; `EditPumpView` also gained duration quick-chips (16.4). New `BabyPreferencesView.swift` (16.8) edits every group, reachable from the newborn **More → Baby Preferences** menu. Builds clean. **Deferred:** diaper defaults (16.7).

> **Implementation note (2026-08-09):** Story 16.11 added. A seventh per-baby attribute, `hiddenQuickActionsRaw` (comma-separated `QuickAction` raws; nil = show all), joins the model — **promote the CloudKit schema Dev→Prod before release**. `BabyDashboardView` builds its Log row, Recent tiles, and totals strip from `baby.visibleQuickActions`, and `BabyPreferencesView` gained a **Show on Home** section of visibility toggles. The screen now covers more than presets, so its title and the More-menu item read "Preferences".

### Bottle feeds

16.1. ✅ As a caregiver, I want a customizable set of bottle-volume quick-select chips per baby (e.g. 60, 90, 120 ml), so that I can log the usual amount in one tap instead of stepping through a value. *(Baby's chips drive `EditFeedView`'s presets; edited in `BabyPreferencesView`.)*

16.2. ✅ As a caregiver, I want to set a default bottle volume that pre-fills a new bottle feed, so that the most common amount is already selected when I open the editor. *(`Baby.defaultBottleVolumeML` pre-fills the create editor.)*

16.3. ✅ As a caregiver, I want to set a default bottle content (formula or expressed breast milk) per baby, so that the feed editor opens pre-set to what this baby usually gets. *(`Baby.defaultBottleContent`.)*

### Pump sessions

16.4. ✅ As a caregiver, I want a customizable set of pump-duration quick-select presets per baby (e.g. 15, 20, 25 min), so that I can fill the duration in one tap when I don't time it live. *(Duration quick-chips in `EditPumpView`; edited in `BabyPreferencesView`.)*

16.5. ✅ As a caregiver, I want a customizable set of pump-volume quick-select chips, so that I can log a typical per-side or combined amount without stepping. *(Drives the combined-total presets in `EditPumpView`.)*

### Nursing & shared defaults

16.6. ✅ As a caregiver, I want to set the default feed kind (bottle or breast) per baby, so that the quick-log and feed editor open to the type I use most for this baby. *(`Baby.defaultFeedKind` chooses the create editor's initial Bottle/Nursing tab from the dashboard and timeline.)*

16.7. As a caregiver, I want defaults for a diaper change (e.g. the usual kind, or a preferred color/consistency for dirty diapers), so that the most common change is fewer taps. *(Optional; low priority within this epic. **Deferred** — not built in the initial Epic 16 pass.)*

### Managing presets

16.8. ✅ As a caregiver, I want to edit each baby's presets and defaults in one place (a per-baby preferences screen), so that I can tune them as the baby grows and my routine changes. *(`BabyPreferencesView`, reached from newborn More → Baby Presets.)*

16.9. ✅ As a caregiver, I want each baby to start with sensible seeded presets derived from my app-wide unit (e.g. ml vs oz volume chips), so that the quick-selects are useful immediately without setup. *(Unit-derived seeds in `BabyPreferences`; a baby stays on seeds until explicitly customized.)*

16.10. ✅ As a caregiver, I want a baby's presets and defaults to sync across all caregivers on the shared dataset (Epic 13), so that everyone logs against the same quick-selects. *(Presets stored on the `Baby` model so they ride the existing share.)*

16.11. ✅ As a caregiver, I want to hide the event types I don't use (e.g. Pump when I never pump, Nursing when I bottle-feed only, or Sleep and Diaper when I don't track them), so that the Home screen carries only my routine. *(`QuickAction` in `NewbornStyle`; hidden set stored on `Baby.hiddenQuickActionsRaw` and toggled in `BabyPreferencesView` → **Show on Home**. Hiding a type drops its tile. Display-only: existing records stay, and Timeline → Add past still logs every type.)*

## Epic 17 — Daily Schedule — *Built*

Projects the rest of a baby's day (naps, feeds, bedtime, dream feed) from what has been logged, and re-plans whenever something changes. Informational only: it never alerts, and the feed-on-demand reminder stays the app's only alarm.

> **Implementation note (2026-12-22):** `ScheduleEngine.project` is a pure function of a `ScheduleDayLog`, the time, and a `ScheduleConfig`. `ScheduleDayLog` sorts raw sleeps into last night, naps, and tonight, and finds the morning wake. `ScheduleConfig` holds every age-dependent number, so a two-nap day is a different config. The default values are one caregiver's routine for a 6-month-old, not medical guidance. Naps carry a minimum and an ideal time awake instead of one fixed value, which lets the last nap move earlier to hold bedtime; it is skipped when no slot fits. `BabySchedule` connects a baby's records to the engine, and `ScheduleNextCard`, `ScheduleView`, and `ScheduleEditView` are the screens. `ScheduleDayLog.assumingPlan` fills in the naps and bedtime nobody logged; they exist only in the plan and are never saved as sleep records. `Baby.scheduleSettingsRaw` and `Baby.scheduleDayRaw` are new attributes, so promote the CloudKit schema Dev→Prod before release.

17.1. ✅ As a caregiver, I want the rest of today's naps, feeds, and bedtime projected from what I have logged, so that I know what comes next.

17.2. ✅ As a caregiver, I want the plan to adjust when a nap is short, late, or skipped, and to tell me why it changed, so that I can trust it. *(`ScheduleProjection.adjustments`, worded by `BabySchedule.reason`.)*

17.3. ✅ As a caregiver, I want to know how late a running nap can go before it costs the last nap, so that I can decide whether to wake the baby. *(`ScheduleEngine.napChoice`.)*

17.4. ✅ As a caregiver, I want a suggested dream feed amount based on the daily target I set, so that a light day can be made up. *(This is the one amount the app proposes, a deliberate exception to 8.24. It is shown only when a target is set and every feed today has an amount.)*

17.5. ✅ As a caregiver, I want a feed during the night's sleep to leave the baby asleep until I tap Awake, so that a dream feed or 5 AM feed does not end the night. *(`NightFeed`, applied in `SleepService.wakeForFeed`. Covers sleeps that start from 6:15 PM on and feeds before 6:00 AM. Daytime feeds still end a sleep.)*

17.6. ✅ As a caregiver, I want a "Next up" card on Home and a Schedule tab in place of the Growth stub, so that the plan is one glance away.

17.7. ✅ As a caregiver, I want to change the nap count, day-sleep cap, and bedtime for each baby, so that the plan keeps up as they grow. *(In Preferences. The schedule is on by default from about 4 to 12 months.)*

17.8. ✅ As a caregiver who logs feeds but not sleep, I want naps and bedtime assumed to go to plan, so that the schedule works without extra logging. *(The first feed from 6:00 AM sets the wake time. A feed 30 minutes or more into an assumed nap ends it; an earlier one moves the nap later. Logged sleeps always win.)*

17.9. ✅ As a caregiver, I want to correct only the nap or wake time that did not go to plan, so that the rest of the day adjusts to match. *("Not asleep yet" and "Already awake" while an assumed nap runs, or tap the nap or wake time in the Schedule tab. A nap whose times are corrected is saved as a normal sleep record.)*

## Epic 18 — Solid Foods — *Built*

Logs solid-food meals and keeps a history of the foods and common allergens a baby has been offered. A meal is separate from a milk feed: it never changes the time since the last feed, the feed reminder, the feeding turn, the schedule, or the daily bottle amount. It records what the caregiver saw. It never suggests a food, never alerts, and never says that a food caused a reaction.

> **Implementation note (2026-12-26):** `SolidMeal` is a new entity and a child of the baby's share, so promote the CloudKit schema Dev→Prod before release. A meal's foods are stored as JSON in `foodsRaw`, each with its own allergens. `FoodHistory` and `AllergenHistory` (`SolidFoods.swift`) are derived from the meals and never stored. Siri logging and CSV import are not built.

18.1. ✅ As a caregiver, I want to log a meal of one or more foods, by typing them or tapping foods we have had before, so that logging is quick. *(`EditSolidMealView`.)*

18.2. ✅ As a caregiver, I want to pick a happy, neutral, or sad face for a meal and record any reaction I saw, so that I remember what they like and can tell our pediatrician. *(Both apply to the whole meal. A reaction can be added later by editing the meal.)*

18.3. ✅ As a caregiver, I want to see every food offered, with the first date, the number of times, and any reactions, so that I know what is new. *(`SolidsListView` → **Foods**. Every logged meal counts, whichever face was picked, because a disliked food may still have been eaten.)*

18.4. ✅ As a caregiver, I want to see which of the nine common allergens the baby has been offered, so that I can answer that question without going through the log. *(**Allergens**. They are first guessed from the food's name by `Allergen.suggested`, and the caregiver can correct them for each food.)*

18.5. ✅ As a caregiver, I want solids on Home and in the Timeline like every other event, and I want to hide them from Home for a baby who has not started. *(`QuickAction.solids`.)*

---

## Proposed (placeholders — no agreed stories yet)

These were discussed but deferred. Stories to be added if/when brought into scope.

- **Epic 14 — Sleep Tracking** *(proposed)* — Start/Stop sleep sessions, "time since last sleep" / awake-window tracking; a Live Activity candidate. TBD.
- **Epic 15 — Medications & Vitamins** *(proposed)* — recurring meds/vitamins (e.g. vitamin D drops) with "last given" tracking and optional reminders. TBD.

_Other lighter ideas raised but not yet scoped: tummy time, milestones, pediatric appointments, notes/photos._
