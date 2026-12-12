# Azeroth Companion

Azeroth Companion is a personal project I build with Codex. It’s a Swift app for Apple silicon Macs running macOS 14 or later. The app reads the Azeroth Survivors game window to scan spell and item catalogs, handle rewards using saved priorities, and automate movement.

![Azeroth Companion Spell Loadout with six Hunter spells selected](Companion/screens/1_spell_loadout.png)

[View all five app screenshots](Companion/README.md#app-screenshots).

## Version 1.0 baseline

This first commit captures the existing companion before the next iteration. For the next version, I plan to improve performance and try a new algorithm. Version 1.0 provides a behavior baseline for comparing those changes.

## Build and test

Install the Swift toolchain through Xcode or the Xcode Command Line Tools. To use the companion in-game, have a separate local installation of Azeroth Survivors. This repository contains the companion source, tests, and build script.

Run the tests from the repository root.

```sh
swift test --package-path Companion
```

To install the signed app into `Companion/`, run `bash Companion/build.sh`. The build requires an **Azeroth Companion Local Signing** identity in your login keychain. See the [companion guide](Companion/README.md) for permissions, setup, and gameplay controls.
