# Turntable models

The 3D record players behind Music's Turntable player style (`App/Turntable/`). The viewer picks one in the player (the
Record Player menu, `TurntableDeck`): Classic, the deck below, or Walnut (the last section).

- `turntable.forma`, `build.py`: the Forma source of the model and the script that exports it as a GLB with its
  printed textures. The sleeve, label and groove prints are not kept here: the app draws its own from each song's cover.
- `motion.py`, `motion.json`: the moving parts' pivots and keyframes (lid, tonearm, stylus guard, platter speed). The
  numbers in `TurntableStage.swift` (lid 54°, arm yaw and pitch, guard angle, disc centre) come from these.
- `prepare.py SOURCE.glb [OUT]`: turns the exported GLB into `App/Turntable/turntable.glb`. It swaps every printed
  image for a 4×4 grey placeholder and drops the anisotropy extension SceneKit doesn't read, so the app ships no
  third-party artwork and the file stays about 1 MB.

The hardware's shape follows a public Sketchfab reference of a belt-drive turntable (by 3DOverstock); the geometry here
was built anew in Forma. Check that reference's licence before reusing the model outside the app.

## Changing the model

1. Edit `turntable.forma`, export with `build.py` (it needs its `textures/` folder; any images do).
2. `Design/turntable/prepare.py exported.glb App/Turntable/turntable.glb`
3. Keep the node and material names `TurntableStage` looks up: `Turntable`, `Dust cover`, `Tonearm`, `Stylus guard`,
   `Platter`, `Record`, `Record sleeve`, `Record label print`, `Sleeve front print`, `Sleeve back print`,
   `Blue sleeve spine`, `Smoked brown acrylic`.
4. Render the stills: `build/turntable/proto/run.sh` (offscreen, a scripted session) and `sheets.sh` for contact sheets.

## The Walnut deck

An open deck in walnut with a turned-metal platter: `App/Turntable/turntable-walnut.glb`, written by
`walnut.py` (plain Python, no other tools):

    Design/turntable/walnut.py

Its shape follows the turntable in [vinyl-deck](https://github.com/madebyalexander/vinyl-deck) (MIT; its
Blender script `tools/assets/deck.py`), rebuilt here part by part; the notice is in
`App/Resources/ThirdPartyNotices.txt`. The file holds the deck alone, under the names the stage looks up (`Turntable`,
`Platter`, `Tonearm`, `stylus`): the record and the sleeves always come from `turntable.glb`, and this deck has no lid
and no stylus guard.

- The script prints where the record sits and how far the arm swings and tips; `TurntableDeck.walnut`'s `shape` in
  `TurntableStage.swift` states the same numbers. Run it again and copy them after changing a measurement.
- Materials are plain colours. The stage adds what a GLB colour can't say (`dressWalnut`): the walnut's grain, a
  picture drawn in code over the body's UVs (each face laid out flat at one scale, the grain along its length), and the
  two bright fans a light draws on turned metal, painted as a picture over the UVs each turned part carries from its
  own axis.
