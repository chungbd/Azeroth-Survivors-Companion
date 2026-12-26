# Azeroth Companion

Azeroth Companion is a Swift app for Azeroth Survivors on Apple silicon Macs running macOS 14 or later. It scans spell and item catalogs, chooses rewards using your saved priorities, and steers your character. I build this personal project with Codex.

![Azeroth Companion Spell Loadout with six Hunter spells selected](Companion/screens/1_spell_loadout.png)

[Setup guide](Companion/README.md#start) · [Movement and health](Companion/README.md#movement-and-health) · [Run logs](Companion/README.md#run-logs) · [Screenshots](Companion/README.md#app-screenshots)

## Version 2.0 · Build 19

Use **Launch Game** in Companion for **Hybrid active** mode. Companion reads reward offers and attack warnings from the game’s output and checks the game window before acting. If you launch the game separately, you can still scan catalogs and use movement in **OCR only** mode. Choose rewards manually in that mode.

- **Adaptive movement** uses the minimap, health bar and boss countdown. Enable **Avoid dangerous attacks** in **Movement** to react to live warnings.
- **Switch to Circle at sub-bosses** uses your Circle direction and timing during a flagged guardian fight. Enable it under [Adaptive movement](Companion/README.md#adaptive-movement) after turning on **Hunt flagged sub-bosses**.
- **Health protection** reads through the white health label. With protection active, three consecutive unreadable gameplay checks make Companion send Esc and stop. Adaptive always uses health protection.
- **Obstacle recovery** gives small minimap shifts an extra check before turning. A stationary map keeps the previous response time.
- **Reward preferences** include per-class skill and item sets, a primary spell, treasure priorities and item history.

## Build and test

Install the Swift toolchain through Xcode or the Xcode Command Line Tools. Run the offline tests from the repository root.

```sh
swift test --package-path Companion
```

To build and install `Companion/Azeroth Companion.app`, use the **Azeroth Companion Local Signing** identity in your login keychain.

```sh
bash Companion/build.sh
```

The game is installed separately. Follow the [companion guide](Companion/README.md) to grant permissions, launch the game and configure your first run.
