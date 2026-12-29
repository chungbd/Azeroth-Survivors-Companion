# Azeroth Companion 2.0 · Build 21

A separate macOS 14+ app for the Apple silicon version of Azeroth Survivors. It uses the visible game window and reads English labels. V2 also reads structured gameplay events from the game’s terminal output. The layout was calibrated against screenshots of game version 0.148.0. The app uses Tesseract when installed and falls back to macOS Vision when it is absent.

[Start](#start) · [Movement and health](#movement-and-health) · [Rewards](#rewards) · [Item history](#item-history) · [Run logs](#run-logs) · [Unit tests](#unit-tests)

## Start

1. Run `bash build.sh` from the **Companion** folder to build the app, then double-click **Azeroth Companion.app** in that folder. See **Rebuilds and permissions** for the signing requirement.
2. Use **macOS Permissions** to grant Screen Recording and input events. On macOS 27.2, the input permission appears under **Privacy & Security → Device Control and Data Access**. Reopen the companion if macOS asks.
3. Close any running copy of the game and click **Launch Game** in Companion. If prompted, select the `AzerothSurvivors` executable beside its `Data` folder.
4. Open **Character** in the game. In Companion, click **Scan current class** or **Scan all classes**. If the game stays in the background, return focus to it within 15 seconds. Let Companion switch classes and read tooltips. It returns to the original class after a successful scan.
5. Open **Armory → Codex** in the game. In **Item Codex**, click **Refresh from game** and return focus to the game. Companion loads cached catalogs on subsequent launches.
6. Choose a class and **Skill Set** in **Spell Loadout**, then pick six favorite spells. In **Item Codex**, choose an **Item Set**, mark favorites and order them under **Treasure priority**. Each class remembers its own sets.
7. Open **Movement** and choose **Standing**, **Forward**, **Circle**, or **Adaptive**. For automatic dodges, choose a moving mode, enable **Avoid dangerous attacks** and check for **Hybrid active**.
8. Click **Start Bot** and start or resume the run in the game. Keep the game window open and unminimized. Another window can cover it. Use **Stop** in Companion or press **Command–Shift–Escape** to stop the bot.

You can change movement, health controls, detection timeout, skill and item sets, favorites, and reward rules while the bot runs. Movement changes take effect on the next gameplay check. **Standing** releases held keys immediately. Reward changes apply to the next decision. Finish any choice already marked for manual selection in the game. While editing an incomplete skill set, the bot uses the last six selected spells until the new set is complete.

The class stays fixed during a run. Stop the bot before switching classes, scanning catalogs or clearing data.

### Game connection

In **Hybrid active** mode, Companion uses the game log to read reward cards. It uses the game window to confirm the reward screen. If a matching offer or required information is missing, choose manually in the game. Companion resumes when gameplay returns. Launching the game separately keeps OCR for gameplay and catalog features. Rewards are manual in **OCR only** mode. You can stop and start the bot mid-run. For a game launched through Companion Build 12 or later, you can also reopen Companion and click **Start Bot** to reconnect to its saved output. On restart, Companion checks any open reward against the log. A reward already open when the app reconnects may need a manual choice, since the previous app could have sent input. Subsequent offers use the live log. Open **Level-Up** yourself to view the offer or preview.

Select a status or error message and press **Command–C**, or click the copy icon beside the status to copy the whole message.

## Movement and health

| Mode | Movement | Health protection |
| --- | --- | --- |
| Standing | Stays in place while handling rewards | Optional |
| Forward | Holds W | Optional |
| Circle | Holds W and taps A or D at the selected interval | Optional |
| Adaptive | Steers in wide loops and adjusts to combat | Always on |

### Health protection

In Standing, Forward and Circle, enable **Press Esc at low health** and set **Health threshold** (1–100%, default 30%). In Adaptive, use **Pause and stop at**. Companion releases movement, sends Esc once and stops the bot when either condition occurs.

- A health reading is at or below the selected threshold.
- Fresh captures continue to show confirmed gameplay, but the health bar is unreadable for one second. Movement releases when the health reading first fails. A readable bar cancels the retry and restores the normal threshold check.

Companion checks health on fresh captures while full screen recognition runs separately. The reader samples five rows so it can read through the white Health label. If the label covers the edge of the fill, Companion uses the last visible green column and may pause early. A sudden hit can take you below the threshold between captures. Resume the game manually and click **Start Bot** when ready.

### Continuous movement during combat

Forward, Circle and Adaptive can continue their current movement if full recognition misses the timer or score but fresh health and other signals still confirm combat. This includes Circle at sub-bosses.

In Hybrid mode, Companion checks the live log first. Advancing game time or fresh motion in the arena or on the minimap during a logged combat phase can confirm play. When neither confirms play, Companion falls back to reading the game screen. Rewards, menus and pauses take priority in both modes.

Companion releases movement after 250 ms without a usable fresh capture. A capture stall alone never sends Esc. Confirmed live combat or a recognized HUD can resume basic movement. A new sub-boss hunt still needs a complete boss countdown and fresh steering evidence.

### Build 21 live retest

The December 29, 2026 retest used a Paladin in Hybrid mode, circling right every 200 ms. After a manual Level-Up pick, the bot resumed movement and used both the live game log and screen recognition to confirm combat.

| Check | Result |
| --- | --- |
| Movement through an unreadable HUD | Circle kept moving for 2.57 seconds through the logged recognition gap. The game log confirmed combat during the gap. |
| Capture freshness | The 250 ms cutoff produced nine brief movement stops. They totaled 1.71 seconds, and the longest lasted 0.32 seconds. Circle resumed after each stop. |
| Low-health pause | At the configured 30% threshold, Companion released movement, sent Esc once, and stopped. |

The signed preview used in the retest was installed as Build 21. The installed app opened with Screen Recording and input event access enabled.

### Attack avoidance

Use **Launch Game** and check for **Hybrid active**. In **Movement**, **Avoid dangerous attacks** defaults to on for Forward, Circle and Adaptive. Companion remembers the setting across launches. If you turned it off in an earlier build, turn it back on here.

Companion briefly changes direction when it receives an eligible warning with at least 150 ms left before impact. A pause, reward or loss of the gameplay HUD can interrupt a dodge. The game log supplies hazard locations and timing without continuous player position, so the bot can react to an attack elsewhere on the map.

### Obstacle recovery

Use a north-up minimap. **Turn once + jump** is the default for moving modes. It turns about 90° in the selected direction and attempts a jump. It waits for progress before treating another stall as a new obstacle. **Turn until clear** checks for progress after each turn and can turn again. **Off** disables recovery turns.

Build 18 measures net movement on a 72 × 72 minimap. A displacement of at least two pixels confirms progress. If two comparisons show some movement below that threshold, Companion waits for another comparison unless the measurement already spans 1.5 seconds. With no displacement, it can turn after two comparisons over 750 ms or one comparison over at least a second.

### Adaptive movement

Choose **Movement → Adaptive**. The bot moves forward in wide loops. It skips pickup detours below **45%** health and sends Esc and stops at **30%** or lower. You can adjust both thresholds. Adaptive always applies the pause threshold, even when the low-health checkbox is off for other modes. Attack warnings still depend on **Avoid dangerous attacks** and a live game log.

**Hunt flagged sub-bosses** starts off. Launch the game through Companion and use a north-up minimap. The bot looks for a red flag with a yellow exclamation mark. It needs a readable heading, a complete boss countdown, and a game log showing that no main boss is active. If it lacks those signals, it skips new hunts. Steering corrects toward the flag in short turns. A blocked approach times out.

**Switch to Circle at sub-bosses** is optional and starts off. Enable **Hunt flagged sub-bosses**, then turn on this option and set **Turn direction** and **Turn every**. These controls share the settings from Circle mode. You can adjust them during the fight.

When Companion confirms arrival, the status shows **Circle at sub-boss**. Adaptive stays selected and resumes its usual steering when the guardian falls, its hoard appears, a main boss arrives or the game log loses track of the encounter. Low health, dodges and obstacle recovery can temporarily override Circle. Turn the option off to restore the usual guardian steering immediately on the next movement check.

**Stop starting hunts before boss** defaults to 30 seconds. At that point the bot leaves unfinished approaches to prepare for the boss. A nearby flag that disappears on successive readable frames, or disappears as the encounter bar appears, signals arrival. The bot keeps circling during that fight until a guardian defeat, a hoard, or a main boss arrival. Low health and immediate hazards still take priority. The bot never treats a missing flag as proof of a kill.

**Experimental crowd and XP steering** starts off. It estimates which side is clearer from red bars and contrast, and looks for small blue glows. Camera angle, terrain and spell effects can cause incorrect or missed detections. Heavy flashes suppress pickup turns. Experiment with **Capture minimap** or **Open Screenshot** to preview recognition without sending input. A valid gameplay screen with uncertain surroundings falls back to wide loops. An unreadable HUD suspends movement.

### Screen recovery

**Gameplay detection timeout** in **Movement** controls how long Companion waits for an unreadable gameplay HUD (1–60 seconds, default 15). Companion releases movement when it loses the HUD. After the timeout, it allows five more seconds for recovery, with up to two extra seconds to confirm a first good frame. If recovery fails, click **Start Bot** once gameplay is visible.

During a run, Companion keeps one capture stream open for the game window. If capture fails, it releases movement and retries the same game process at increasing intervals of up to 2.8 seconds. Keep the window unminimized. Capture outages do not use up the HUD recovery period. Movement resumes after two verified gameplay frames. Use **Stop** to cancel reconnection.

## Rewards

Each class has three Skill Sets and three Item Sets. Existing favorites go into Set 1.

**Spell Loadout → Primary spell** saves one optional favorite per class and Skill Set. Existing sets start with None. For offers up to and including rank 5, the primary wins unless another favorite is at least two rarity tiers higher. A Rare primary beats Epic and yields to Legendary. **Prefer new favorite spells** applies when the primary is absent, unassigned, or offered at rank 6 or higher. While you edit a set, the bot uses the last six complete favorites and their matching primary.

**Treasure priority** lists your favorites in order. Select an item in **Item Codex**, click **Favorite for** the selected class and use the arrows to reorder it. The five slots above the list show the top two rings, two trinkets and one amulet. You can add backups beyond those slots.

Companion skips swaps that would replace the same or a higher-priority favorite. If every match is protected, it waits for you without rerolling. **Prefer new items** gives favorites that fill empty slots priority over upgrades and replacements.

Among the remaining eligible favorites, Companion picks the first item on your list within one rarity tier of the rarest candidate. If the best card is Epic, an earlier Rare can win. An Uncommon cannot win even if no Rare appears.

Companion waits for a fresh Level-Up frame at least 600 ms after each logged offer. If the game has not responded after five seconds, Companion can retry the same slot once. The visible cards must match the active offer and the slot must still win under your preferences. A tie keeps the original choice. When the log omits the class, all three spells must also belong to the selected class’s scanned catalog. A failed check leaves the choice to you and records the reason in the run logs.

Companion waits up to 1.5 seconds for the screen to catch up when the game reports a new reward type, such as a Guardian hoard immediately after Level-Up. For both Item Sets and Item history, Companion checks all three card names and rarities against the log before using visible slot information. It reads the bottom line of tall cards separately and can check a fresh frame once if slot information is still unclear. A verified empty-slot favorite can win if it outranks every uncertain favorite even when those are counted as new. When uncertainty could change the choice, select the reward manually.

### Amulets and Treasure

Turn on **Wait for unlisted amulets** in **Treasure** to choose manually when an amulet outside your active Item Set or item history list meets the selected minimum rarity. The default minimum is **Legendary**. This includes new amulets for an empty slot and replacements, even if the swap would lower your rank. A verified upgrade to the Legendary amulet you already wear is eligible for automatic selection even if you equipped it manually during this run.

When a Legendary amulet would replace a worn amulet, the bot pauses for you to choose in the game. It resumes when gameplay returns. To let the bot apply your treasure rules to these offers, enable **Let the bot replace worn amulets with Legendary amulets** in **Treasure** before starting the bot.

Even with automatic replacement enabled, Companion pauses for you when a listed Legendary amulet would lower your rank or replace an equally or more highly prioritized item. It also pauses if it cannot verify the swap. You can choose any card in the game. For other amulets, Companion skips lower or unverified replacement ranks and considers the remaining favorites. A new amulet without a rank badge starts at rank 1.

In **Treasure**, **Confirm amulet swaps automatically** is on by default. Companion presses Enter once after verifying both buttons and both amulets for its own eligible pick. Turn it off to confirm or cancel the swap yourself. Both modes keep the same rank and Legendary review rules.

In **Treasure → Legendary amulet upgrades**, Companion asks you to choose when an eligible favorite ring or trinket meets the minimum rarity, **Epic or better** by default. With only lower-rarity alternatives, Companion picks the Legendary upgrade. Turn off **Ask me when a ring or trinket meets this minimum** to automatically pick the qualifying ring or trinket. Set the minimum to **Off** to use the usual rarity and priority rules. **Prefer new items** and replacement checks still apply first.

Companion waits at least 600 ms for a fresh Treasure frame. When the game omits an upgrade footer, Companion checks for both a logged rank above 1 and a before-and-after stat change such as `+24% » +28%`. If the slot is still unclear, Companion checks the visible cards. Explicit replacements keep their swap protections.

Companion ignores incomplete or repeated Treasure cards while a reward closes in hybrid mode. A fresh logged Level-Up or Treasure can then proceed without inheriting a manual pause from the closing screen. For amulet swaps, Companion reads both lines of each name and can retry a failed match on one fresh frame. It still requires the matching bot pick, both buttons and both amulets before pressing Enter.

Before enabling numbered rerolls, manually verify that a numbered **Reroll** uses a free charge and leaves your gold unchanged. The checkbox for enabling them appears on both reward screens.

### Item history

Open **Item history** in **Item Codex** or **Treasure**. When a bot run ends, Companion saves the class’s Treasure choices in order, including repeat picks and upgrades. The run list includes stopped runs that had Treasure choices. It records picks during the run, so an item that was later replaced still appears.

- **Use this run** uses the selected run’s items in order of first pick.
- Under **Recommended**, choose what to **Prioritize** and click **Use recommendations**. Companion remembers the choice for each class. While recommendations are active, you can also change it in **Treasure** or **Item Codex**.
- The default order is **Runs chosen**, **Highest rank**, **Best rarity**, then **Most recent pick**. Your selection goes first. The remaining criteria break ties in their original order. Each item counts once per run. Upgrades contribute to peak rank, best rarity and recency. Known ranks and rarities beat missing values when compared.
- Hover over an item for its scanned Codex details. Use **Remove** to hide a recommendation for this class, including on future runs. **Restore** brings it back. These changes leave saved runs, other classes and Item Sets intact.
- **Return to Item Set** restores the class’s saved set. You can switch while the bot runs. New priorities apply at the next decision. Rarity, empty-slot preferences and replacement checks still apply.

While a Treasure offer is open, Companion watches the game for card clicks and keys 1–3. It matches the observed slot or bot input to the offer when the dialog advances or closes. Pressing **R** clears the previous cards until Companion reads a fresh offer. The status area reports when manual capture is unavailable or a pick was missed.

Companion restores available rank and rarity details from older run logs by matching each run and its ordered card names. A missing or assumed rank appears as **Rank unknown**. Use **Choose item…** to fill a missing pick or change a recorded choice. The item's rank and rarity follow the selected card.

If exactly one shared item goes up one rank between consecutive offers, **Item history** may suggest the earlier pick. Review the card and evidence, then choose **Confirm**, select a different card or **Dismiss**. Pending and dismissed suggestions stay out of both priority lists. Confirming an earlier offer records its own rank and rarity.

History is saved locally in `~/Library/Application Support/AzerothCompanion/item-history.json` and survives log and scan cleanup.

## Run logs

In the toolbar’s **Logs & Cache** menu, use **Open Log** for the rotating `bot.log` and **Open Run Logs** for the latest run under `~/Library/Logs/AzerothCompanion/Runs/`. Each run has a readable `summary.txt` and a `settings.json` snapshot. JSONL files group recorded events, rewards, hazards, movement, recognition and errors. Join records using `runID` and sort by `sequence` to reconstruct the timeline. Time fields include a UTC timestamp and milliseconds since the bot started. Input records describe keys sent. Response records describe game events or screen transitions observed afterward. A recorded dodge counts as an attempt.

The `screenshots` folder saves small crops from the game window after recognition failures, with links in `recognition.jsonl`. Crops include the HUD, health bar, minimap, reward heading or character heading, depending on what failed. OCR retry crops can include the enhanced image. Each reason has a five-second cooldown and a run stores up to 100 images. Run summaries update every 30 seconds and at stop. Companion keeps up to 30 completed runs within a 1 GB total budget and removes the oldest completed runs first. The files stay on this Mac.

**Clear Bot Logs**, **Clear Run Logs**, and **Clear Cache** are available while the bot is idle. **Clear Cache** removes scanned skills, items and icons. Scan again to restore matching selections from your saved sets.

### Troubleshooting a run

Start with the stop reason in `summary.txt` and the initial preferences in `settings.json`. Use these records to check what happened during play.

| Symptom | What to check |
| --- | --- |
| The bot stopped near low health | Look for `low_health` and `healthPercent` in `events.jsonl`. The percentage is the reading that triggered Esc. |
| The bot stopped with `health_unreadable` | Look for `health_read_timeout` in `events.jsonl` and `combat_health_unreadable_started` in `recognition.jsonl`. |
| Warnings appeared without a dodge | Check `avoidDangerousAttacks` in `settings.json` and any `avoidance_changed` events. In `hazards.jsonl`, inspect `avoidance` and match `hazardId` to `dodge_started` and `dodge_finished`. |
| The bot turned repeatedly | In `movement.jsonl`, compare `obstacle_turn` with `obstacle_recovered` or `obstacle_still_blocked`. Build 18 records `windowMs`, `comparisons`, `displacementX` and `displacementY` for each measurement. |
| Movement stopped when the game window stopped updating | Look for `capture_expired` and `combat_frame_timing` in `recognition.jsonl` and `capture_stale` in `movement.jsonl`. Compare the capture gap, the age of the processed frame and the release delay. Keep the game window open and unminimized. |
| The timer or score was unreadable during movement | Check `combat_evidence` in `recognition.jsonl` for the selected source and `combat_movement_resumed` in `movement.jsonl` for input restored from a fresh combat check. |
| The run ended on a defeat or victory screen | In Hybrid mode, look for `game_ended` in `events.jsonl`. The bot releases movement when it receives the result. |

## Rebuilds and permissions

The build requires an **Azeroth Companion Local Signing** identity in your login keychain. Keep that identity for future rebuilds so macOS can recognize the new build as the same app. The app is installed only after the new signature passes verification. A new Mac, a replacement certificate, or a different bundle identifier requires new privacy grants.

## Unit tests

Run from the directory that contains `Companion`.

```sh
swift test --package-path Companion
```

The tests use generated images and sample recognition text. Set `COMPANION_CAPTURE_DIR` to a private directory outside the repository to run either optional replay.

| Test | Required files |
| --- | --- |
| `testLocalGameCaptures` | Original minimap and combat captures named `flag.png` and `battle.png`, plus `frame-0.png` through `frame-7.png` from the start of a run |
| `testSavedSessionCompatibility` | A saved `catalog.json` and a game output file named `game.log` with start, guardian and boss events |

For the saved-session replay, copy `catalog.json` and the completed session’s log from `~/Library/Application Support/AzerothCompanion/` and its `Game Output/` subfolder. Name the log copy `game.log`. Make a separate copy before launching another game because Companion can remove the previous log, leaving a symbolic link broken.

```sh
COMPANION_CAPTURE_DIR="$HOME/CompanionReplay" swift test --package-path Companion --filter testSavedSessionCompatibility
```

Run the Companion executable with `--observe-game` to save eight game-window frames to a private temporary directory and print its path. This diagnostic sends no inputs. From the repository root, use `bash Companion/build.sh --preview` to sign a diagnostic copy in `Companion/.build/Preview.app` without replacing the regular bundle.

The standard tests run offline. They need no running game, screenshots, or Screen Recording permission.

## Verify recognition with game screenshots

**Open Screenshot** in the toolbar runs recognition without sending any game input. Choose your cached favorites first to preview reward decisions.

The `--check` diagnostic uses the original Azeroth Survivors reference captures. Pass the Mage Character screen first, followed by the level-up offer, treasure offer, and Armory Codex. Run from the repository root and substitute the paths to those game captures.

```sh
"./Companion/Azeroth Companion.app/Contents/MacOS/AzerothCompanion" --check \
  ~/Desktop/screen_1.png ~/Desktop/screen_2.png \
  ~/Desktop/screen_3.png ~/Desktop/screen_4.png
```

## App screenshots

These images show the original 1.0 interface. Build 18 adds Adaptive movement, item history and additional reward controls.

### Spell Loadout

![Hunter spell catalog with six favorites selected and class scan controls](screens/1_spell_loadout.png)

### Movement

![Circle mode with a minimap preview, turn settings, gameplay timeout, and low-health threshold](screens/2_movement.png)

### Level-Up

![Three spell offers with their rarities and ranks, with Auto Shot selected as the pick](screens/3_level_up.png)

### Treasure

![Treasure settings for Legendary amulet replacement and numbered rerolls](screens/4_treasure.png)

### Item Codex

![Hunter item catalog with five gear slots, a ranked treasure priority list, and selected item details](screens/5_item_index.png)
