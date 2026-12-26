# AetherEngine

`Scripts/build-apple-aether.sh` builds the third player engine (`Docs/aether-engine.md`, issue #6588) from
`Packages/AetherBridge`: the dynamic framework `YXAether`, which compiles in AetherEngine with the changes in
`Patches/`. `Frameworks/`
links to the script's output in `build/Aether/`: `YXAether.xcframework` and the FFmpeg frameworks AetherEngine calls.
The app embeds them all and links none of them (`App/AetherEngineLoader.swift` loads `YXAether` at run time).

| Component | Version | Commit | License | How it ships |
|---|---|---|---|---|
| [AetherEngine](https://github.com/superuser404notfound/AetherEngine) | 7.83.1 | `83ca75107dd41c6925bcefb479accccac3ded7d7` | LGPL-3.0 with an App Store / DRM exception (`LICENSE`) | Compiled into `YXAether.framework`, a dynamic framework, with the changes in `Patches/`. Optional traits on: `DualLayerDolbyVision` (Dolby Vision 7 FEL composer) and `DolbyVisionFelCurves` (FEL curve fold), `TrueHDObjectAudio` and `DTSXObjectAudio` (object sound, `Docs/object-audio.md`); off: Dolby Vision stills. See the licence note below. |
| [FFmpegBuild](https://github.com/superuser404notfound/FFmpegBuild) (FFmpeg n9.1, dav1d, zimg, libzvbi) | 4.1.3 | `ed3acf56523c8f8559994484ca5207faee103b0c` | FFmpeg LGPL-2.1-or-later, dav1d BSD-2-Clause, zimg WTFPL, libzvbi LGPL-2.0-or-later (its `ure.c` MIT) (`LICENSES/`) | The published prebuilt `AetherLib*.xcframework`s, copied unchanged (minus the visionOS slices), embedded as dynamic frameworks. Their source and build record: the FFmpegBuild tag, `BUILD-INFO.txt`. |
| [LibDovi](https://github.com/superuser404notfound/LibDovi) (quietvoid's `dolby_vision` crate from dovi_tool) | 2.2.0 | `caff700968700467c089a3f38c8b4180620518b5` | MIT (`LICENSES/libdovi.MIT.txt`) | Static library inside `YXAether.framework`. |
| [LibTrueHD](https://github.com/superuser404notfound/LibTrueHD) (the `truehd` crate) | 3.2.1 | `75d2090039f09a52ac7bcc81e78fb2dafb1371af` | MIT (`LICENSES/libtruehd.MIT.txt`), the crate Apache-2.0 (`LICENSES/truehd.Apache-2.0.txt`, `LICENSES/truehd.NOTICE.txt`) | Static library inside `YXAether.framework`. |
| Anime4K (bloc97), the line-art scaler's weights | in AetherEngine | | MIT, notice in AetherEngine's `Sources/AetherEngine/Video/Metal/LineArtShaderSource.swift` | Compiled into AetherEngine. |

`Packages/AetherBridge/Package.resolved` pins all of them; SMBClient appears there only because AetherEngine's
package declares it (its `AetherEngineSMB` product is not linked).

## Licence notes

- **AetherEngine** is LGPL-3.0 with an exception that allows App Store and TestFlight distribution. The source
  is the tag above plus `Patches/`, which publishes every change: today one fix taken from AetherEngine's own main
  branch (commit `04355a40`, #10092), to be dropped once the pinned version has it. It is also linked
  dynamically (its own framework), so a user can replace it.
- **Dolby Vision FEL traits.** `DualLayerDolbyVision` and `DolbyVisionFelCurves` are AetherEngine's own code (same
  licence), but AetherEngine flags them as possibly patent-encumbered: "These components may be subject to
  third-party patent licensing; an integrator that enables one is responsible for its own licensing." Its
  `Docs/dolby-vision-fel.md` says the composer's MMR and enhancement-layer steps are "covered by live Dolby patents
  (the MMR family runs to 2032)" and recommends the curve fold for a host without a Dolby Vision licence. Whether
  either ships in a release is the owner's decision (`Docs/dolby-vision-fel.md`).
- **Object audio traits.** `TrueHDObjectAudio` and `DTSXObjectAudio` carry the same warning from AetherEngine about
  third-party patents (Dolby, DTS). Whether they ship is the owner's decision too (`Docs/object-audio.md`).
- **FFmpeg** stays in its own dynamic frameworks (`AetherLib*`), as FFmpegBuild's README asks, next to the app's
  own static FFmpeg (`Vendor/FFmpeg`) for TVMedia and mpv. The two never mix: `YXAether` is linked against the
  `AetherLib*` frameworks, and with two-level namespaces each of its FFmpeg calls is bound to them (checked with
  `nm -m`), not to the app's copy, which AetherEngine's docs warn about.
- The app adds `YXAether.framework` (about the AetherEngine code) and the nine `AetherLib*` frameworks per platform;
  see `Docs/aether-engine.md` for the measured sizes.
