Dolby Vision RPUs, each a start code and the NAL unit's payload (without its two header bytes).

- `mel-p7.bin`, `fel-p7.bin`: profile 7 RPUs with a minimal and a full enhancement layer, from dovi_tool's test assets
  (`assets/tests/mel_orig.bin`, `fel_orig.bin`; https://github.com/quietvoid/dovi_tool, MIT licence,
  Copyright (c) quietvoid).
- `mel-p81.bin`, `fel-p81.bin`: the same converted to profile 8.1 by dovi_tool 2.3.4
  (`dovi_tool editor -i <rpu> -j '{"mode": 2}'`).

`remux-dv7.mkv` (one level up) is a 10-bit PQ test picture whose frames carry these profile 7 RPUs by turns, each
after an enhancement-layer NAL unit (type 63), with a profile 7 configuration: an x265 test picture, the units and
the dvcC box added by a short script.

The same file with its enhancement layer (RPUs included) as a stream of its own, made by `split-layers.c`:

- `remux-dv7-bd.m2ts`: a UHD Blu-ray's layout, the base layer on PID 0x1011 and the enhancement layer on 0x1015, M2TS
  (192-byte packets), no Dolby Vision record on either (`split remux-dv7.mkv remux-dv7-bd.m2ts bd`).
- `remux-dv7-tracks.mkv`: two tracks, the base track's record declaring the base and enhancement layers, the
  enhancement track's the enhancement layer alone (`dual`).
- `remux-dv7-dolby.mp4`: Dolby's MP4 layout, a plain HEVC base track and an enhancement track with its record (`dolby`).
- `remux-dv7-base.m2ts`: the Blu-ray layout's base layer alone, which is no Dolby Vision (`blts`).
- `remux-dv7-norpu.mkv`: `remux-dv7.mkv` with its RPUs and enhancement layer stripped and its profile 7 record kept,
  a stale record on an HDR10 base (`ffmpeg -i remux-dv7.mkv -map 0 -c copy -bsf:v 'filter_units=remove_types=62|63'`).
