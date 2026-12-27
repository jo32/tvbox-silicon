# Music enhancement (#10307)

Settings › Local Cache › **Enhance Low-Bitrate Songs**, off by default. Songs in the song cache that are MP3s of 128 kbps or less get a second, enhanced copy, made on the device in the background. It plays from the next time the song is played. The original file is never changed, and switching the setting off deletes the copies.

It *estimates* what the MP3 encoder removed. It does not bring the original back.

**The model isn't on the CDN yet.** Its license and hosting need the owner's decision (see License). Until `models.json` lists `music-enhance-apollo`, switching the setting on says the model isn't available.

## Where it is

- `Sources/TVCore/MusicEnhanceModel.swift`: decodes a song in pieces, transforms it, runs the network on the Neural Engine, writes the copy.
- `Sources/TVCore/MusicEnhancer.swift`: when it may run, one song at a time.
- `Sources/TVCore/MusicSongCache.swift`: keeps each copy beside its song, counts it in the cache's size and deletes it with the song.
- `Scripts/music-enhance/convert.py`: makes the Core ML package and its entry for `models.json`.
- `Tests/TVCoreTests/MusicEnhanceTests.swift`: with `MUSIC_ENHANCE_MODEL` and `MUSIC_ENHANCE_SONGS` set, also runs the real network.

## How it works

- The network ([Apollo](https://github.com/JusperLee/Apollo), 16.5M parameters, 34 MB at half precision) sees 2.01 s of stereo at a time. The outer 0.54 s on each side only gives it context, so pieces join without seams.
- It guesses loudness much better than timing. Below the MP3's cut-off, its loudness goes on the MP3's own phase. Above the cut-off, where the MP3 has nothing, the sound is the network's own.
- The copy is Apple Lossless, about 1,000 kbps. AAC at 256 kbps took back half of the gain at 128 kbps. A copy is only made if it fits in the song cache without pushing a song out.
- It waits in Low Power Mode, at a serious thermal state, for two minutes after a memory warning, and with less than 600 MB available to the app. While it waits, the network is out of memory.
- It needs a Neural Engine. If the first runs take longer than the sound they cover, it stops and says the device is too slow.

## Measurements

Nine 12-second clips from Wikimedia Commons (CC0, CC BY, CC BY-SA; electronic, pop, piano, jazz, choir), encoded with LAME, compared with the originals. LSD is the log-spectral distance and lower is better. SI-SDR compares the waveforms in dB and higher is better.

| kbps | Version | SI-SDR | LSD | LSD below 15.5 kHz | LSD above the cut-off | Closer than the MP3 below 15.5 kHz |
| --- | --- | --- | --- | --- | --- | --- |
| 64 | MP3 | 17.11 | 3.792 | 3.483 | 5.177 | |
| 64 | **App** | 15.45 | 1.068 | 0.828 | 1.125 | 9 of 9 |
| 96 | MP3 | 19.78 | 2.668 | 1.303 | 4.558 | |
| 96 | **App** | 18.08 | 0.954 | 0.700 | 1.068 | 9 of 9 |
| 128 | MP3 | 22.53 | 2.240 | 0.651 | 4.412 | |
| 128 | **App** | 20.21 | 0.863 | 0.589 | 1.044 | 8 of 9 |
| 128 | Apollo alone | 12.44 | 0.850 | 0.579 | 1.044 | 9 of 9 |
| 128 | Copying lower tones up (no network) | 22.47 | 1.120 | 0.651 | 1.452 | 0 of 9 |
| 128 | hifi-gan-bwe above the cut-off | 22.16 | 1.310 | 0.651 | 1.872 | 0 of 9 |
| 192 | MP3 | 29.21 | 1.775 | 0.375 | 3.948 | |
| 192 | Apollo, mixed as in the app | 23.14 | 0.788 | 0.417 | 1.147 | 0 of 9 |
| 320 | MP3 | 37.59 | 1.237 | 0.178 | | |
| 320 | Apollo alone | 17.84 | 0.931 | 0.583 | | 0 of 9 |

So it is offered up to 128 kbps only. At 192 and 320 kbps the MP3 is closer to the original in the range people hear. The waveform is further from the original at every bitrate. No listening test was done.

Speed on an M5 Pro that was busy with other work: the Neural Engine took 7.3 s per minute of stereo without overlap, about 16 s with it. The whole job took 7.5 s for a 12 s clip in a debug build. The first load took 20 to 30 s, while Core ML prepares the network. The network took about 300 MB. **No iPhone, iPad or Apple TV was measured.**

## License

- Apollo's code and weights are [CC BY-SA 4.0](https://huggingface.co/JusperLee/Apollo). That allows commercial use with credit. The converted file must be offered under the same license, without added restrictions.
- It was trained on MUSDB18-HQ and MoisesDB, both offered for non-commercial use only. Whether that limits the weights is unsettled, and Apollo's authors don't address it.

## Publishing the model

Only after the owner has decided. Convert it, upload the files under `cdn/music/`, then add `entry.json` to `models.json` (see [ai-upscaling.md](ai-upscaling.md)):

```
python Scripts/music-enhance/convert.py <Apollo checkout, e84bcacc> <pytorch_model.bin, c68bd80f> out
```
