"""Runs inside build/asr-eval-venv-sherpa (sherpa-onnx). usage: phonon_asr_worker.py MODEL_DIR ITEMS_JSON OUT_JSON
ITEMS_JSON is [{id, path}] of 16 kHz mono WAVs. OUT_JSON is {"clips": [{id, text, ms, audioSeconds}], loadSeconds, peakBytes}.
ms is decode time for the clip with the model warm (load excluded)."""
import json, pathlib, resource, sys, time, wave
import numpy as np
import sherpa_onnx
sys.path.insert(0, str(pathlib.Path(__file__).parent))
import vad

# The model card decodes 60 s windows; longer audio is cut at quiet points (vad.split_long, nothing dropped).
WINDOW_SECONDS = 60
NUM_THREADS = 4
PCM_SCALE = 32768.0

model_dir, items_path, out_path = sys.argv[1:4]
started = time.time()
recognizer = sherpa_onnx.OfflineRecognizer.from_transducer(
    encoder=f'{model_dir}/encoder.int8.onnx', decoder=f'{model_dir}/decoder.int8.onnx',
    joiner=f'{model_dir}/joiner.int8.onnx', tokens=f'{model_dir}/tokens.txt',
    num_threads=NUM_THREADS, model_type='nemo_transducer', provider='cpu')
load_seconds = time.time() - started

def decode(piece):
    stream = recognizer.create_stream()
    stream.accept_waveform(vad.RATE, piece)
    recognizer.decode_stream(stream)
    return stream.result.text.strip()

def read(path):
    with wave.open(path) as source:
        return np.frombuffer(source.readframes(source.getnframes()), dtype=np.int16).astype(np.float32) / PCM_SCALE

items = json.load(open(items_path))
decode(read(items[0]['path'])[:vad.RATE * 3])  # warm-up, not scored
clips = []
for item in items:
    audio = read(item['path'])
    begun = time.time()
    text = ' '.join(decode(piece) for piece in vad.split_long(audio, WINDOW_SECONDS, vad.RATE)).strip()
    clips.append({'id': item['id'], 'text': text, 'ms': round((time.time() - begun) * 1000, 1), 'audioSeconds': len(audio) / vad.RATE})
    print(item['id'], round(len(audio) / vad.RATE), 's audio', clips[-1]['ms'], 'ms', flush=True)
json.dump({'clips': clips, 'loadSeconds': load_seconds, 'peakBytes': resource.getrusage(resource.RUSAGE_SELF).ru_maxrss}, open(out_path, 'w'))
