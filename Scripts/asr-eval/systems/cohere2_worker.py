"""Runs inside build/asr-eval-venv-cohere2 (Python 3.13, transformers main, torch on MPS).
usage: cohere2_worker.py MODEL_DIR ITEMS_JSON OUT_JSON
ITEMS_JSON is [{id, path}] of 16 kHz mono WAVs. OUT_JSON has the fluidasr CLI's shape, so
fluid_common.transcribe_by reads it: {clips: [{id, text, ms, audioSeconds}], peakBytes, loadSeconds}."""
import json, pathlib, resource, sys, time
import numpy as np
import soundfile, torch
from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import vad

# The processor splits audio over 35 s at quiet points itself, but a whole meeting track would then
# reach generate as one batch of every window. vad.split_long cuts windows of at most WINDOW_SECONDS
# the same way, each under the 35 s the model takes in one pass, and BATCH of them go to generate at once.
WINDOW_SECONDS = 30.0
BATCH = 8

model_dir, items_path, out_path = sys.argv[1:4]
started = time.time()
processor = AutoProcessor.from_pretrained(model_dir)
model = AutoModelForSpeechSeq2Seq.from_pretrained(model_dir, dtype=torch.bfloat16).to('mps')
peak_gpu_bytes = 0

def transcribe(windows):
    global peak_gpu_bytes
    inputs = processor.apply_transcription_request(windows, language='en', transcript_mode='verbatim')
    inputs = inputs.to(model.device, dtype=model.dtype)
    with torch.inference_mode():
        outputs = model.generate(**inputs)
    peak_gpu_bytes = max(peak_gpu_bytes, torch.mps.driver_allocated_memory())
    return processor.decode(outputs, skip_special_tokens=True, audio_chunk_index=inputs['audio_chunk_index'])

transcribe([np.zeros(vad.RATE * 2, dtype=np.float32)])
load_seconds = time.time() - started
clips = []
for item in json.load(open(items_path)):
    audio, rate = soundfile.read(item['path'], dtype='float32', always_2d=False)
    began = time.time()
    windows = list(vad.split_long(audio, WINDOW_SECONDS, rate))
    texts = [text.strip() for n in range(0, len(windows), BATCH) for text in transcribe(windows[n:n + BATCH])]
    torch.mps.synchronize()
    ms = round((time.time() - began) * 1000)
    clips.append({'id': item['id'], 'text': ' '.join(t for t in texts if t), 'ms': ms, 'audioSeconds': round(len(audio) / rate, 2)})
    print(item['id'], round(len(audio) / rate), 's audio', ms, 'ms', round(peak_gpu_bytes / 1e9, 1), 'GB GPU peak', flush=True)
    torch.mps.empty_cache()
# ru_maxrss is bytes on macOS and leaves out most of the Metal heap, so the GPU peak is added.
json.dump({'clips': clips, 'loadSeconds': round(load_seconds, 2),
           'peakBytes': resource.getrusage(resource.RUSAGE_SELF).ru_maxrss + peak_gpu_bytes}, open(out_path, 'w'))
