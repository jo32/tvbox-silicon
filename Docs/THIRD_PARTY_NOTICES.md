# Third-Party Dependencies

Yingxia's original code is licensed under GPL-3.0-only; see the root [LICENSE](../LICENSE). This project license does not replace or relicense third-party components. Their existing license texts, copyright notices, and redistribution requirements continue to apply.

## Shared DEX interpreter

[DexLoom](https://github.com/speedyfriend433/DexLoom) is distributed under the MIT License. The vendored license and version record are retained in `Vendor/DexRuntime/`. The app includes its license text in `App/Resources/ThirdPartyNotices.txt`.

## Turntable player style: the Walnut deck

The Walnut record player in Music's Turntable style follows the measurements of the turntable model in [vinyl-deck](https://github.com/madebyalexander/vinyl-deck) (MIT License; its `tools/assets/deck.py`). `Design/turntable/walnut.py` rebuilds that shape without Blender and writes `App/Turntable/turntable-walnut.glb`; none of vinyl-deck's rendered pictures, sounds or fonts are used. The app includes its license text in `App/Resources/ThirdPartyNotices.txt`.

## Plugin runtime (Java host, all platforms)

| Dependency | License | Notes |
| --- | --- | --- |
| [unidbg](https://github.com/zhkl0228/unidbg) | Apache-2.0 | Android native library and JNI compatibility |
| [Unicorn](https://github.com/unicorn-engine/unicorn) | GPL-2.0 | CPU emulation, distributed through the `unidbg-unicorn2` Maven dependency |
| [dex2jar](https://github.com/ThexXTURBOXx/dex2jar) | Apache-2.0 | DEX-to-JVM bytecode conversion |
| [Eclipse Temurin OpenJDK](https://adoptium.net/) | GPL-2.0 with Classpath Exception | Mac only; the bundled runtime retains its `legal` directory |
| OkHttp | Apache-2.0 | HTTP client |
| Gson | Apache-2.0 | JSON serialization |
| Android JSON implementation | Apache-2.0 | Android-compatible JSON behavior |
| jsoup | MIT | HTML parsing |

Direct Maven dependency versions are recorded in `Runtime/JavaHost/pom.xml`. Refer to each dependency's own license and notices for its complete terms and transitive components.

Third-party source plugins are loaded from the configured subscription URL and are not bundled with the app. The controlled test JAR is maintained by this project.

## iPhone, iPad and Apple TV plugin runtime

The iOS and tvOS apps link the JVM and the native emulation stack statically. Their license texts are bundled from `App/Resources/RuntimeLicenses/`.

| Dependency | License | Notes |
| --- | --- | --- |
| [OpenJDK mobile](https://github.com/openjdk/mobile) | GPL-2.0 with Classpath Exception | Zero interpreter, commit pinned in `Scripts/build-apple-jvm.sh`, with local patches under `Runtime/AppleRuntime/patches/` |
| [Unicorn](https://github.com/unicorn-engine/unicorn) | GPL-2.0 (some parts LGPL-2.0) | Built with the TCI interpreter, commit pinned in `Scripts/build-apple-interpreter.sh` |
| [Capstone](https://github.com/capstone-engine/capstone) | BSD-3-Clause (LLVM-derived parts under the LLVM license) | Disassembler used by unidbg |
| [Keystone](https://github.com/keystone-engine/keystone) | GPL-2.0 (LLVM-derived parts under the LLVM license) | Assembler used by unidbg |
| [libffi](https://github.com/libffi/libffi) 3.4.8 | MIT | Foreign calls for the JVM |
| [JNA](https://github.com/java-native-access/jna) | Apache-2.0 | Native bindings used by unidbg |

How Unicorn's and Keystone's GPL-2.0 terms apply to apps that embed this runtime is still an open question (see the [runtime extraction plan](runtime-extraction-plan.md)).

## JavaScript engine

[QuickJS-ng](https://github.com/quickjs-ng/quickjs) v0.17.0 (MIT) runs the bundled lightweight source ports on every platform and JavaScript sources on iPhone, iPad and Apple TV. Its engine sources are vendored unmodified in `Vendor/QuickJS/`, with the license and an upstream record (`UPSTREAM.md`).

## Media repackaging

[FFmpeg](https://ffmpeg.org) n8.1.3 (LGPL-2.1-or-later) reads MKV, AVI, FLV, WMV, RMVB and MPEG files so AVPlayer can play them. `Scripts/build-apple-ffmpeg.sh` builds it from unmodified upstream sources with only LGPL parts enabled and links it statically; `Vendor/FFmpeg/` keeps the license and an upstream record (`UPSTREAM.md`). The complete source of the app, including that script, is available under the GPL, so the library can be rebuilt and relinked.

[dav1d](https://code.videolan.org/videolan/dav1d) 1.5.4 (BSD-2-Clause, `Vendor/FFmpeg/LICENSE.dav1d`) decodes AV1 for that library on devices without an AV1 hardware decoder. The same script builds it from unmodified upstream sources into the static library.

## Styled subtitles

[libass](https://github.com/libass/libass) 0.17.5 (ISC) draws ASS/SSA subtitles with their fonts, positions and effects. It uses [FreeType](https://freetype.org) 2.15.0, under the FreeType License (FTL; FreeType is dual-licensed, and this app takes it under the FTL rather than GPLv2), [HarfBuzz](https://harfbuzz.github.io) 15.1.0 (Old MIT; its Universal Shaping Engine tables are MIT, © Microsoft Corporation) and [FriBidi](https://github.com/fribidi/fribidi) 1.0.18 (LGPL-2.1-or-later). `Scripts/build-apple-libass.sh` builds all four from unmodified upstream sources and links them statically; `Vendor/LibASS/` keeps their licenses and an upstream record (`UPSTREAM.md`). As with FFmpeg, the complete source of the app, including that script, is available under the GPL, so FriBidi can be rebuilt and relinked.

Portions of this software are copyright © 1996-2026 The FreeType Project (https://freetype.org). All rights reserved.

## Second player engine

[mpv](https://mpv.io) 0.41.0 (LGPL-2.1-or-later, built with `-Dgpl=false`) and [libplacebo](https://code.videolan.org/videolan/libplacebo) 7.360.1 (LGPL-2.1-or-later) play files that AVPlayer can't show as they are, such as HDR video on a screen without HDR. `Scripts/build-apple-mpv.sh` builds both from upstream sources plus the patches in `Vendor/MPV/patches` (four from Streamyfin's [MPVKit](https://github.com/streamyfin/MPVKit) fork, including the AVFoundation video output by Alex Kim, and one of ours), against the FFmpeg and libass above, and links them statically; `Vendor/MPV/` keeps the license and an upstream record (`UPSTREAM.md`). As with FFmpeg, the complete source of the app, including that script and the patches, is available under the GPL, so the libraries can be rebuilt and relinked.

## Read Aloud

[sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) v2.0.4 (Apache-2.0) runs the novel reader's voice on iPhone, iPad and Mac, on [ONNX Runtime](https://github.com/microsoft/onnxruntime) 1.28.2 (MIT, with its third-party notices). Linked with them: kaldi-native-fbank, kaldi-native-io, kaldi-decoder, kaldi-hmm-gmm, kaldifst, OpenFst and simple-sentencepiece (Apache-2.0), KISS FFT (BSD-3-Clause), utf8proc (MIT and Unicode), hclust-cpp (BSD-2-Clause), nlohmann/json (MIT) and Eigen's unmodified headers (MPL-2.0). `Scripts/build-apple-sherpa-onnx.sh` builds them from unmodified upstream sources and links them statically; `Vendor/SherpaOnnx/` keeps their licenses and an upstream record (`UPSTREAM.md`).

On iPhone, iPad and Mac GPUs the voice runs on [MLX Swift](https://github.com/ml-explore/mlx-swift) 0.33.0 (MIT), with Kokoro's network vendored from [mlx-audio-swift](https://github.com/Neywa-Labs/mlx-audio-swift) (MIT, copyright © 2025 Prince Canuma); `Sources/KokoroMLX/` keeps its license and an upstream record (`UPSTREAM.md`).

The voice, [Kokoro-82M v1.1-zh](https://huggingface.co/hexgrad/Kokoro-82M-v1.1-zh) by hexgrad (Apache-2.0), is not part of the app; it downloads when a reader asks for it.

## Manga colorizing

[ColorUNet-Manga-61M](https://huggingface.co/PianoNic/ColorUNet-Manga-61M) by PianoNic (MIT License; its encoder was initialised from timm's `convnext_tiny.fb_in1k`, Apache-2.0) colours black-and-white comic pages in the reader (Colorize Pages), running on the ONNX Runtime above through a small C API of ours (`Scripts/sherpa-onnx-extras/yingxia-colorizer.*`). The model is not part of the app: the fp16 graph (`onnx/colorizer-fp16.onnx`, 66,146,262 bytes, SHA-256 `6635a423146e10d3e253fd15c118b187c159a7916fa29b8c2c49ccc1c472a552`) downloads from its Hugging Face repository when a reader turns the switch on, and is checked against that size and digest before it is kept. Upstream notes its later training stages used copyrighted manga pages that are not redistributed and are not part of the model repository; whether training on them is permitted depends on jurisdiction, which matters before commercial use.

## Reference implementation

The scripts of the recommended sources are not part of this app: the sources service serves them and the app
runs them. The reference implementations they are adapted from, with their attribution, modification records
and licenses, are recorded with those scripts.
The native sample-by-sample CENC media preparation is implemented for Yingxia. No Electron, FFmpeg,
captured user cookies, or fixed device IDs are bundled.

[FongMi/TV](https://github.com/FongMi/TV) is a GPL-3.0 reference implementation. The local reference checkout, when present, retains its own Git history and license. It is not included as an app build target. Its `quickjs/src/main/assets/js/lib/cheerio.min.js` and `crypto-js.js` assets (commit `c616c0aa3613e87529791587a9f71b78c278c991`) are copied unmodified into `Runtime/ScriptHost/assets/js/lib/` and bundled with the script host. Its `cat.js`, `gbk.js`, and `similarity.js` assets are copied unmodified from commit `4a11089cb6a1377cbf437ebccd24468296357132` into the same directory. The upstream license is retained as `Runtime/ScriptHost/LICENSE.assets` and `ScriptHost/LICENSE.assets` in the app. Embedded library copyright notices are preserved.

## Node.js (Mac)

The bundled standalone Node.js binary retains its complete distributed license and third-party notices in `ScriptHost/LICENSE.node`. `Scripts/build-script-host.sh` copies that file from the selected Node distribution. The Mac release (`Scripts/build-universal-hosts.sh`) joins the official nodejs.org arm64 and x64 builds of the same version into one universal binary and ships their LICENSE. The development validation used Node 25.0.0 on macOS arm64. Subscription scripts and remote modules are downloaded on demand and are not bundled.

## Python runtime (Mac)

`Scripts/build-python-host.sh` bundles a relocatable CPython from [python-build-standalone](https://github.com/astral-sh/python-build-standalone), installed by uv. CPython is distributed under the PSF License; its license and the notices for its bundled components remain at `PythonHost/python/lib/python3.12/LICENSE.txt`. The validation used CPython 3.12.11 on macOS arm64.

The spider libraries are pinned in `Runtime/PythonHost/requirements.txt`. Each one keeps its license in its `*.dist-info` directory under `PythonHost/site-packages`.

| Dependency | License |
| --- | --- |
| requests, cryptography | Apache-2.0 (cryptography is also available under BSD-3-Clause) |
| urllib3, charset-normalizer, beautifulsoup4, soupsieve, cffi | MIT |
| idna, lxml (bundles libxml2 and libxslt under MIT), pyquery, cssselect, pycparser | BSD |
| pycryptodome | BSD-2-Clause and public domain |
| certifi | MPL-2.0 |
| typing-extensions | PSF-2.0 |

`Runtime/PythonHost/base/spider.py` is an original implementation of the CatVod Python spider interface. It contains no TVBox source code. Subscription spiders are downloaded on demand and are not bundled.

## Mac updater (Sparkle)

[Sparkle](https://sparkle-project.org) 2.10.0 (MIT) updates the Mac app in place (`App/MacUpdater.swift`): it reads the release feed, downloads and installs signed updates in the background, and relaunches the app. Sparkle bundles code from bsdiff, sais-lite and Ed25519 under their own permissive licenses, reproduced with its own. The app includes its license text in `App/Resources/ThirdPartyNotices.txt`.

## Mac detail aurora (ColorfulX)

[ColorfulX](https://github.com/Lakr233/ColorfulX) 6.2.1 (MIT) draws the aurora backdrop on the Mac detail page (`App/DetailAurora.swift`). It brings in three packages by the same author, all MIT: ColorVector 2.0.0, DisplayLink 3.0.1 and SpringInterpolation 3.0.1. The app includes its license text in `App/Resources/ThirdPartyNotices.txt`.

## Yearly recap 3D scenes (ThreeRT)

[ThreeRT](https://github.com/meshy-dev/ThreeRT) (MIT, Meshy LLC) draws the yearly recap's 3D scenes in the iPhone and iPad app where a build includes it ([threert.md](threert.md)). It contains three.js (MIT), wgpu (MIT or Apache-2.0) and the other libraries whose licenses ship in `ThreeRT.framework/licenses`.

## Rating logos

The rating badges (`App/RatingBadges.swift`) show each site's own mark next to its score, to say where the score
comes from. The marks are SVGs in `App/Assets.xcassets/Ratings`, bundled with the app and never fetched. They were
flattened for the asset catalog (`<use>` references and CSS classes written out as plain shapes and attributes,
metadata removed); shapes and colors are unchanged. Each mark is a trademark of its owner.

| Asset | Source | Terms |
| --- | --- | --- |
| `RatingIMDb` | [IMDB Logo 2016.svg](https://commons.wikimedia.org/wiki/File:IMDB_Logo_2016.svg) (Wikimedia Commons) | Public domain on Commons; IMDb trademark |
| `RatingTMDB` | TMDB's "Primary short" logo, [Logos & Attribution](https://www.themoviedb.org/about/logos-attribution) | TMDB's attribution rules |
| `RatingTrakt` | [Trakt.tv-favicon.svg](https://commons.wikimedia.org/wiki/File:Trakt.tv-favicon.svg) (Wikimedia Commons), Trakt's mark | Public domain on Commons; Trakt trademark, shown as the attribution Trakt's API policy asks for |
| `RatingDouban` | The [Simple Icons](https://simpleicons.org) `douban` glyph (simple-icons 13.21.0, CC0-1.0) in white on Simple Icons' Douban green (#007722), as on Douban's app icon | CC0-1.0; Douban trademark |
| `RatingBangumi` | Drawn for Yingxia after Bangumi's (bgm.tv) TV-cat mark, in Bangumi's pink (#F09199) | Our drawing; Bangumi trademark, shown to name the score's source |
| `RatingTomatoFresh`, `RatingTomatoRotten` | [Rotten Tomatoes.svg](https://commons.wikimedia.org/wiki/File:Rotten_Tomatoes.svg), [Rotten Tomatoes rotten.svg](https://commons.wikimedia.org/wiki/File:Rotten_Tomatoes_rotten.svg) (Wikimedia Commons, after Pentagram's 2018 icons) | Public domain on Commons; Rotten Tomatoes trademark |
| `RatingPopcornUpright`, `RatingPopcornSpilled` | [Rotten Tomatoes positive audience.svg](https://commons.wikimedia.org/wiki/File:Rotten_Tomatoes_positive_audience.svg), [Rotten Tomatoes negative audience.svg](https://commons.wikimedia.org/wiki/File:Rotten_Tomatoes_negative_audience.svg) (Wikimedia Commons) | Public domain on Commons; Rotten Tomatoes trademark |
| `RatingMetacritic` | [Metacritic logo Roundel.svg](https://commons.wikimedia.org/wiki/File:Metacritic_logo_Roundel.svg) (Wikimedia Commons) | Public domain on Commons; Metacritic trademark |
| `RatingLetterboxd` | [Letterboxd-Logo-H-Pos-RGB.svg](https://commons.wikimedia.org/wiki/File:Letterboxd-Logo-H-Pos-RGB.svg) (Wikimedia Commons), cropped to its three dots | Public domain on Commons; Letterboxd trademark |
