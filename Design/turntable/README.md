# Turntable model

The 3D record player behind Music's Turntable player style (`App/Turntable/`).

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
