#!/bin/bash
# Packages Generate Subtitles' speech model (#6337, #6380) for the app's model CDN, unchanged from its upstream releases:
#   SenseVoice-Small int8 (sherpa-onnx conversion, 2024-07-17) + Silero VAD v4.
# Writes <out>/speech/sense-voice-small-int8/{model.int8.onnx.part1,.part2,tokens.txt,silero_vad.onnx}, the catalog
# entry for models.json (<out>/speech-model-entry.json), and a models.json with only that entry (<out>/models.json), which
# a debug build reads with `-qaSpeechModelCatalog http://<host>/models.json` to test the download before publishing.
#
# Publishing (owner): upload <out>/speech/ under yingxia/models/v1/ on the CDN, then add speech-model-entry.json to the
# "models" array of yingxia/models/v1/models.json. See Docs/speech-subtitles.md › Owner steps.
#
# Usage: Scripts/package-speech-model.sh <out folder>
set -euo pipefail
OUT=${1:?usage: $0 <out folder>}
RELEASE=https://github.com/k2-fsa/sherpa-onnx/releases/download
NAME=sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17
PREFIX=speech/sense-voice-small-int8
mkdir -p "$OUT/$PREFIX" "$OUT/work"
cd "$OUT/work"
[ -f "$NAME.tar.bz2" ] || curl -fL --retry 3 -o "$NAME.tar.bz2" "$RELEASE/asr-models/$NAME.tar.bz2"
[ -f silero_vad.onnx ] || curl -fL --retry 3 -o silero_vad.onnx "$RELEASE/asr-models/silero_vad.onnx"
tar xjf "$NAME.tar.bz2" "$NAME/model.int8.onnx" "$NAME/tokens.txt" "$NAME/LICENSE"
M="$OUT/$PREFIX"
# Two parts of a size the CDN takes (it refuses single files much over 160 MB); the app joins parts that share a name.
SIZE=$(stat -f %z "$NAME/model.int8.onnx" 2>/dev/null || stat -c %s "$NAME/model.int8.onnx")
HALF=$(( (SIZE + 1) / 2 ))
split -b "$HALF" "$NAME/model.int8.onnx" "$M/model.int8.onnx.part"
mv "$M/model.int8.onnx.partaa" "$M/model.int8.onnx.part1"
mv "$M/model.int8.onnx.partab" "$M/model.int8.onnx.part2"
cp "$NAME/tokens.txt" silero_vad.onnx "$M/"
cd "$OUT"
python3 - "$PREFIX" <<'PY'
import hashlib, json, os, sys
prefix = sys.argv[1]
def entry(path, name):
    data = open(path, "rb").read()
    return {"path": path, "name": name, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
files = [entry(f"{prefix}/model.int8.onnx.part1", "model.int8.onnx"), entry(f"{prefix}/model.int8.onnx.part2", "model.int8.onnx"),
         entry(f"{prefix}/tokens.txt", "tokens.txt"), entry(f"{prefix}/silero_vad.onnx", "silero_vad.onnx")]
model = {"id": "sense-voice-small-int8", "kind": "speech",
         "license": "FunASR Model License 1.1, FunAudioLLM/SenseVoice (SenseVoiceSmall); sherpa-onnx k2-fsa (Apache-2.0); Silero VAD (MIT)",
         "files": files}
json.dump(model, open("speech-model-entry.json", "w"), indent=2, ensure_ascii=False)
json.dump({"version": 1, "models": [model]}, open("models.json", "w"), indent=2, ensure_ascii=False)
print(json.dumps(model, indent=2))
print("total bytes:", sum(f["size"] for f in files))
PY
rm -rf "$OUT/work/$NAME"
