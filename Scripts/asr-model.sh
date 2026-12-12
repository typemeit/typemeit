#!/bin/sh
# Fetches a speech model's Core ML files from the Hugging Face revision
# pinned in the Makefile, with the terms the weights ship under, and packs
# them into one reproducible tar for typeme.it. The app downloads that tar,
# hash-pinned, and never touches Hugging Face itself.
#
#   Scripts/asr-model.sh <ultra|nano> <revision> <out dir>
#
# Writes <out dir>/<name>-<revision prefix>/... and its .tar. The folder is
# what the app loads: for ultra `AsrModels.loadLocal(from:version:)`, for
# nano `CoherePipeline.loadModels`.
set -eu

MODEL="$1"
REVISION="$2"
OUT="$3"
case "$MODEL" in
    # ModelNames.ASR.requiredModelsV3 for AsrModelVersion.ultra and the
    # vocabulary. Licence: CC-BY-4.0, on the model card.
    ultra)
        REPO="FluidInference/parakeet-ultra-coreml"
        PREFIX="parakeet-ultra"
        WANT="Preprocessor.mlmodelc Encoder.mlmodelc Decoder.mlmodelc JointDecisionv3.mlmodelc parakeet_vocab.json README.md"
        ;;
    # The q8 export's newest files only: the v3 encoder and v4 decoder
    # (FluidAudio #1242), the word timestamp head and its tokenizer (#1240),
    # and the vocabulary. Licence: Apache-2.0, on the model card.
    nano)
        REPO="FluidInference/cohere-transcribe-2.0-nano-coreml"
        PREFIX="cohere-transcribe-2-nano"
        WANT="q8/cohere_encoder_v3.mlmodelc q8/cohere_decoder_cache_external_v4.mlmodelc q8/cohere_alignment_head.mlmodelc q8/alignment_tokenizer.json q8/vocab.json README.md"
        ;;
    *) echo "usage: $0 <ultra|nano> <revision> <out dir>" >&2; exit 2 ;;
esac
NAME="$PREFIX-$(printf '%s' "$REVISION" | cut -c1-8)"
DIR="$OUT/$NAME"
TAR="$OUT/$NAME.tar"

mkdir -p "$DIR"
# Each wanted path is a file or a folder (a compiled model); q8/ is dropped
# so the folder holds the files side by side.
curl -fsSL "https://huggingface.co/api/models/$REPO/tree/$REVISION?recursive=true" |
python3 -c '
import json, sys
want = sys.argv[1].split()
for e in json.load(sys.stdin):
    if e["type"] != "file": continue
    p = e["path"]
    if any(p == w or p.startswith(w + "/") for w in want):
        print(p)
' "$WANT" | while read -r path; do
    dest="${path#q8/}"
    mkdir -p "$DIR/$(dirname "$dest")"
    curl -fsSL "https://huggingface.co/$REPO/resolve/$REVISION/$path" -o "$DIR/$dest"
    echo "  $dest"
done

# A deterministic tar: sorted entries, no owner, epoch timestamps, so the
# same revision always hashes the same.
python3 - "$OUT" "$TAR" "$NAME" <<'PY'
import os, sys, tarfile
out, tar_path, folder = sys.argv[1:]
def clean(info):
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    info.mtime = 0
    return info
with tarfile.open(tar_path, "w", format=tarfile.USTAR_FORMAT) as tar:
    for dirpath, dirnames, filenames in os.walk(os.path.join(out, folder)):
        dirnames.sort()
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            tar.add(full, arcname=os.path.relpath(full, out), filter=clean)
PY
echo "$TAR"
