Dolby Vision RPUs, each a start code and the NAL unit's payload (without its two header bytes).

- `mel-p7.bin`, `fel-p7.bin`: profile 7 RPUs with a minimal and a full enhancement layer, from dovi_tool's test assets
  (`assets/tests/mel_orig.bin`, `fel_orig.bin`; https://github.com/quietvoid/dovi_tool, MIT licence,
  Copyright (c) quietvoid).
- `mel-p81.bin`, `fel-p81.bin`: the same converted to profile 8.1 by dovi_tool 2.3.4
  (`dovi_tool editor -i <rpu> -j '{"mode": 2}'`).

`remux-dv7.mkv` (one level up) is a 10-bit PQ test picture whose frames carry these profile 7 RPUs by turns, each
after an enhancement-layer NAL unit (type 63), with a profile 7 configuration: an x265 test picture, the units and
the dvcC box added by a short script.
