"""Cohere Transcribe 2 Nano as FluidAudio 0.18.6 runs it (Core ML: INT8 encoder, FP16 decoder, Neural
Engine), through Scripts/asr-eval/cohereasr with FluidAudio's default sliding 35 s windows. The weights
are FluidInference/cohere-transcribe-2.0-nano-coreml's q8 folder, downloaded to
build/asr-eval-models/cohere-transcribe-2.0-nano-coreml (528 MB)."""
from . import fluid_common

NAME = 'cohere2-nano-coreml'
PACKAGE = fluid_common.PACKAGE.parent / 'cohereasr'
SCRATCH = fluid_common.REPO / 'build/asr-eval-cohereasr'
MODEL_DIR = fluid_common.REPO / 'build/asr-eval-models/cohere-transcribe-2.0-nano-coreml/q8'

def transcribe_chunked(chunking, name, items):
    if not (MODEL_DIR / 'cohere_encoder.mlmodelc').exists():
        raise SystemExit(f'Core ML weights missing: download FluidInference/cohere-transcribe-2.0-nano-coreml q8/ into {MODEL_DIR.parent}')
    cli = fluid_common.binary(PACKAGE, SCRATCH)
    return fluid_common.transcribe_by(lambda kind: [cli, chunking, str(MODEL_DIR)], name, items)

def transcribe(items):
    return transcribe_chunked('sliding', NAME, items)
