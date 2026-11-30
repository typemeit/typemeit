"""Phonon ASR (Infatoshi/phonon-asr-parakeet-tdt-0.6b-v2-onnx, CC-BY-SA-4.0, int8 ONNX, 661 MB) through
sherpa-onnx on the CPU, in build/asr-eval-venv-sherpa. The weights are downloaded by hand into
build/asr-eval-models/phonon-asr (revision 76fbda42, SHA-256 from the repo's listing); the worker
(phonon_asr_worker.py) decodes 60 s windows. Dictations and meeting tracks run as separate processes so each has
its own peak memory; CPU % of the worker is sampled once a second."""
import json, os, pathlib, subprocess, tempfile, threading
from . import fluid_common

NAME = 'phonon-asr'
REPO = fluid_common.REPO
PYTHON = REPO / 'build/asr-eval-venv-sherpa/bin/python'
WEIGHTS = REPO / 'build/asr-eval-models/phonon-asr'
WORKER = pathlib.Path(__file__).with_name('phonon_asr_worker.py')

def sample_cpu(pid, samples, stopped):
    while not stopped.wait(1.0):
        cpu = subprocess.run(['ps', '-o', '%cpu=', '-p', str(pid)], capture_output=True, text=True).stdout.strip()
        if cpu:
            samples.append(float(cpu))

def run_kind(group):
    with tempfile.TemporaryDirectory() as tmp:
        listing, out = os.path.join(tmp, 'items.json'), os.path.join(tmp, 'out.json')
        json.dump(group, open(listing, 'w'))
        process = subprocess.Popen([str(PYTHON), str(WORKER), str(WEIGHTS), listing, out])
        samples, stopped = [], threading.Event()
        sampler = threading.Thread(target=sample_cpu, args=(process.pid, samples, stopped))
        sampler.start()
        process.wait()
        stopped.set()
        sampler.join()
        if process.returncode:
            raise SystemExit(f'{NAME}: worker exited {process.returncode}')
        result = json.load(open(out))
    cpu = {'mean': round(sum(samples) / len(samples), 1), 'peak': max(samples), 'samples': len(samples)} if samples else None
    return result, cpu

def transcribe(items):
    converted = [{'id': i['id'], 'path': fluid_common.wav(i['path'], i['id'])} for i in items]
    texts, timings = {}, {}
    for kind, prefix in (('dictation', 'd-'), ('meeting', 'm-')):
        group = [i for i in converted if i['id'].startswith(prefix)]
        if not group:
            continue
        result, cpu = run_kind(group)
        for clip in result['clips']:
            texts[clip['id']] = clip['text']
        timings[kind] = {'peakBytes': result['peakBytes'], 'loadSeconds': result['loadSeconds'], 'cpuPercent': cpu,
                         'gpuPercent': None, 'clips': [{k: c[k] for k in ('id', 'ms', 'audioSeconds')} for c in result['clips']]}
    fluid_common.save_timings(NAME, timings)
    return texts
