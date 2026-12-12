# Azeroth Companion

A separate macOS 14+ app for the Apple silicon version of Azeroth Survivors. It uses the visible game window and reads English labels. The layout was calibrated against screenshots of game version 0.148.0. The app uses Tesseract when installed and falls back to macOS Vision when it is absent.

## Start

1. Run `bash build.sh` from the **Companion** folder to build the app, then double-click **Azeroth Companion.app** in that folder. See **Rebuilds and permissions** for the signing requirement.
2. Use **macOS Permissions** to grant Screen Recording and input events. On macOS 27.2, the input permission appears under **Privacy & Security → Device Control and Data Access**. Reopen the companion if macOS asks.
3. Open **Character** in the game. In the companion, click **Scan current class** or **Scan all classes**. If the game does not come forward automatically, return focus to it within 15 seconds. Let the companion switch classes and read tooltips. It returns to the original class on a successful scan.
4. Open **Armory → Codex** in the game. In **Item Codex**, click **Refresh from game** and return focus to the game. The companion loads cached catalogs and preferences on subsequent launches.
5. Choose your class and six favorite spells. In **Item Codex**, select an item and click **Favorite for** the selected class. Use the arrows in **Treasure priority** to put your most wanted items first. You can add backups beyond the five slots shown above the list. Those slots show the class’s top two rings, two trinkets and one amulet. The companion picks the highest rarity among eligible favorites and uses list order to break ties. It pauses if the pick would replace higher-priority gear or if the replacement is unclear.
6. Open **Movement**, choose **Standing**, **Forward**, or **Circle**, and click **Start Bot**. Start or resume the run in the game, then switch to your work app. Keep the game window open and unminimized. Another window can cover it. The bot sends movement and reward keys directly to Azeroth Survivors. Use **Stop** in the companion or press **Command–Shift–Escape** to stop the bot.

Turn on **Prefer new items** in **Item Codex** to pick a favorite that fills an empty gear slot before upgrading or replacing worn gear. When several favorites can fill an empty slot, the companion compares their rarity, then their list order.

In **Movement**, enable **Press Esc at low health** and set **Health threshold** (1–100%, default 30%) before starting the bot. The bot reads the visible player health bar in all movement modes. At or below your threshold it releases movement, sends Esc once to open the game menu, and stops. Resume the game manually and click **Start Bot** when ready.

**Gameplay detection timeout** in **Movement** controls how long the bot waits for an unreadable gameplay HUD (1–60 seconds, default 15). It releases movement after consecutive unreadable frames and resumes automatically when gameplay is recognized again. If the timeout expires, click **Start Bot** once gameplay is visible. HUD recognition retries with an inverted, high-contrast image before treating a frame as unreadable.

When a Legendary amulet would replace a worn amulet, the bot pauses for you to choose in the game. It resumes when gameplay returns. To let the bot apply your treasure rules to these offers, enable **Let the bot replace worn amulets with Legendary amulets** in **Treasure** before starting the bot.

Before enabling numbered rerolls, manually verify that a numbered **Reroll** uses a free charge and leaves your gold unchanged. The checkbox for enabling them appears on both reward screens.

**Standing** handles rewards while stationary. **Forward** holds W. **Circle** holds W and taps A or D using **Turn direction** and **Turn every**. For Forward and Circle, **Obstacle recovery** can be **Off**, **Turn once** per stall, or **Turn until clear** (the default). With recovery enabled, the bot uses the north-up minimap to detect stalls, keeps W held, and turns about 90° in the selected direction. **Turn until clear** checks for forward progress after each turn before returning to regular movement.

## Rebuilds and permissions

The build requires an **Azeroth Companion Local Signing** identity in your login keychain. Keep that identity for future rebuilds so macOS can recognize the new build as the same app. The app is installed only after the new signature passes verification. A new Mac, a replacement certificate, or a different bundle identifier requires new privacy grants.

## Unit tests

Run from the directory that contains `Companion`.

```sh
swift test --package-path Companion
```

The tests use generated images and sample recognition text. They need no running game, screenshots, or Screen Recording permission.

## Verify recognition with game screenshots

Use **Open Log** to reveal `~/Library/Logs/AzerothCompanion/bot.log` in Finder. The log includes timestamped reward decisions, sent inputs, gameplay recognition failures, and Circle movement. The app keeps the current log and one previous log, rotating at 1 MiB.

**Open Screenshot** in the toolbar runs recognition without sending any game input. Choose your cached favorites first to preview reward decisions.

The `--check` diagnostic uses the original Azeroth Survivors reference captures. Pass the Mage Character screen first, followed by the level-up offer, treasure offer, and Armory Codex. Run from the repository root and substitute the paths to those game captures.

```sh
"./Companion/Azeroth Companion.app/Contents/MacOS/AzerothCompanion" --check \
  ~/Desktop/screen_1.png ~/Desktop/screen_2.png \
  ~/Desktop/screen_3.png ~/Desktop/screen_4.png
```

## App screenshots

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
