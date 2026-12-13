<p align="center">
  <img src="Useful Information/BuckRogers.png" width="260">
  <img src="Useful Information/CongoBongo.png" width="260">
  <img src="Useful Information/FutureSpy.png" width="260">
  <img src="Useful Information/Ixion.png" width="260">
  <img src="Useful Information/MonacoGP.png" width="260">
  <img src="Useful Information/Razzmatazz.png" width="260">
  <img src="Useful Information/SpaceTactics.png" width="260">
  <img src="Useful Information/Subroc3D.png" width="260">
  <img src="Useful Information/SuperZaxxon.png" width="260">
  <img src="Useful Information/Turbo.png" width="260">
  <img src="Useful Information/Zaxxon.png" width="260">
</p>

<h1 align="center">Sega82 FPGA Core</h1>

<p align="center">
  Arcade hardware implementation for MiSTer FPGA
</p>

---

## Overview

FPGA implementation of **Zaxxon (1982)** and Sega's other games of 1980–1984 on five arcade boards: Zaxxon (with
Super Zaxxon, Future Spy, Congo Bongo, Razzmatazz and Ixion), Turbo, Buck Rogers / Subroc-3D (the Z80-3D system),
Space Tactics and the TTL-logic Monaco GP. One core runs them all; the `.mra` you launch selects the game and its
board, and the core switches its clock to that board's crystal.

This core targets MiSTer FPGA and aims for accurate gameplay behavior, video timing, and sound reproduction.

---

## Core Information

| Field        | Value |
|--------------|--------|
| Core Name    | Sega82 |
| Developer    | Sega |
| Players      | 1–2 alternating |

## Games

11 games, plus 16 other versions in `_alternatives`:

| Game | Year | Genre | MAME set | Other versions (`_alternatives`) |
|------|------|-------|----------|----------------------------------|
| Buck Rogers: Planet Of Zoom | 1982 | Shooter | `buckrog` | (Not Encrypted, Set 1), (Not Encrypted, Set 2), Zoom 909 |
| Congo Bongo | 1983 | Platform | `congo` | Congo Bongo (Rev C, 3 Board Stack), Tip Top (3 Board Stack) |
| Future Spy | 1984 | Shooter | `futspy` | – |
| Ixion | 1983 | Shooter | `ixion` | – |
| Monaco GP | 1980 | Driving | `monacogp` | Monaco GP (Set 2) |
| Razzmatazz | 1983 | Shooter | `razmataz` | – |
| Space Tactics | 1981 | Shooter | `stactics` | – |
| Subroc-3D | 1982 | Shooter | `subroc3d` | – |
| Super Zaxxon | 1982 | Shooter | `szaxxon` | – |
| Turbo | 1981 | Driving | `turbo` | Turbo (Encrypted: Program 1262-1264, 1363-1365, Rev A, Rev B, Rev C), Indianapolis (Bootleg Of Turbo) |
| Zaxxon | 1982 | Shooter | `zaxxon` | Zaxxon (Japan), (Set 2, Unknown Rev), (Set 3, Unknown Rev), Jackson |

---

## Controls

Default MiSTer gamepad mapping:

| Games | D-Pad / Joystick | A | B | X | Y | Select | Start | Right Shoulder | Left Shoulder |
|-------|------------------|---|---|---|---|--------|-------|----------------|---------------|
| Zaxxon, Super Zaxxon, Congo Bongo, Subroc-3D | Move | Fire | – | – | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Future Spy | Move | Fire | Button 2 | – | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Buck Rogers | Move | Fire | Button 2 | Button 3 | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Razzmatazz, Ixion | Move; dial (D-pad, mouse, spinner, right stick) | Fire | – | – | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Space Tactics | Move | Button 1 | Button 2 | Button 3 | Button 4 | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Turbo | Steering wheel (D-pad, mouse, spinner, right stick) | Accelerate | – | Gear Shift | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |
| Monaco GP | Steering wheel (D-pad, mouse, spinner, right stick) | Accelerate | Gear Shift | – | – | Insert Coin | 1 Player Start | 2 Player Start | Pause |

---

## Features

- Arcade-accurate CPU timing, with the clock switched per board to its own crystal
- Discrete sound boards modelled (Zaxxon, Congo Bongo drums, Turbo, Buck Rogers, Subroc-3D, Space Tactics)
- High score saving support on every game with a MAME hiscore entry
- Wheel / Dial Speed option (16 steps) for Turbo, Monaco GP, Razzmatazz and Ixion
- MAME artwork for Buck Rogers, Congo Bongo, Monaco GP, Subroc-3D, Super Zaxxon, Turbo and Zaxxon (`_artwork` folder)
- Flip Screen option: the whole picture turned 180° in the core (HDMI and analog)
- MiSTer-compatible .mra provided
- Verified ROM definitions with checksums

---

## ROM Requirements

ROM files are **not included**.

To use this arcade core, you must provide legally obtained ROM files.

To simplify setup:

- `.mra` files are provided in the **Releases** section.
- The `.mra` specifies all required ROM files along with checksums.
- The ROM `.zip` filename corresponds to the naming convention used by the MAME project.

For setup instructions and environment configuration, refer to:

MiSTer Arcade ROM guide:  
https://github.com/MiSTer-devel/Main_MiSTer/wiki/Arcade-Roms

---

## Installation

1. Copy the core `.rbf` file to your MiSTer `/_Arcade/cores` folder.
2. Copy the `.mra` files to your MiSTer `/_Arcade` folder, including the `_alternatives` folder (other versions of
   the games) and the `_artwork` folder (versions with MAME artwork).
3. Place the appropriate ROM `.zip` files in your `/games/mame` directory.
4. Launch the core from the MiSTer Arcade menu.

---

## Legal Notice

This project contains **no copyrighted game data**.

Users are responsible for obtaining and using ROM files in accordance with applicable laws.

Do not request ROM files in issues or discussions.

---

## Credits

FPGA core development: RodimusFVC  
Original arcade games © Sega (and the bootleg makers)

---
