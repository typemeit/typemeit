# The speech model. The app itself builds with xcodegen and xcodebuild -- see
# CLAUDE.md.
#
#   make fresh-install      build the dev app and run it as a fresh install, to test onboarding
#   make fresh-install-restore  quit it and put the dev app's own preferences back
#   make asr-model          fetch the speech model's files and tar them (MODEL=nano for Nano)
#   make asr-model-sums     print the ModelStore.swift constants for the tar
#   make asr-model-verify   check the tar against what ModelStore.swift pins
#   make asr-model-publish  put the tar on typeme.it/models and print its URL
#   make asr-model-verify-url   re-download the published tar and hash it
#   make eval               score the clean-up prompt on Apple Intelligence
#   make meeting-eval       score meeting summaries and titles on Apple Intelligence
#   make asr-eval ARGS=...  score speech models and diarizers against AssemblyAI (Scripts/asr-eval/README.md)
#   make asr-eval-test      unit tests for the asr-eval scoring
#   make site-shots         build the dev app and retake the website's app shots (web/shots)
#   make model-trials      build docs/model-trials.md and typeme.it/models from docs/model-trials.json
#   make diarizer-model     fetch both speaker models' files and tar them
#   make diarizer-model-sums    print the DiarizerModelStore.swift constants for the tar
#   make diarizer-model-verify  check the tar against what DiarizerModelStore.swift pins
#   make diarizer-model-publish put the tar on typeme.it/models and print its URL
#   make diarizer-model-verify-url  re-download the published tar and hash it

# The speech models, each at a pinned Hugging Face revision, mirrored to
# typeme.it in one tar so the app never fetches from Hugging Face and gets
# exactly the files that were tested. MODEL=ultra (the default: Parakeet
# Ultra, FluidAudio's AsrModelVersion.ultra) or MODEL=nano (Cohere Transcribe
# 2.0 Nano, opt in from settings) picks which the asr-model targets build.
MODEL ?= ultra
ULTRA_REVISION := 95eaa59a39d4394f047a4dc5cce480388a60d1b6
NANO_REVISION := 98f452ae43451bd13c66d9a9ef697f439c5e8a61
ifeq ($(MODEL),nano)
ASR_REVISION ?= $(NANO_REVISION)
ASR_TAR := build/asr/cohere-transcribe-2-nano-$(shell echo $(ASR_REVISION) | cut -c1-8).tar
else
ASR_REVISION ?= $(ULTRA_REVISION)
ASR_TAR := build/asr/parakeet-ultra-$(shell echo $(ASR_REVISION) | cut -c1-8).tar
endif

# Where the app downloads models from: the typemeit-releases R2 bucket, served
# by worker.js. The file names carry their version, so a new model is a new key.
MODELS_URL := https://typeme.it/models
R2_PUT := npm ci --silent --prefix Scripts/r2-put && node Scripts/r2-put/put.mjs
IMMUTABLE := public, max-age=31536000, immutable

# What the shipped app will accept. It hashes the file after downloading and
# throws away anything that does not match, so publishing a file that disagrees
# with these is publishing a download that can only fail.
STORE := TypeMeIt/ModelStore.swift
# The pin whose fileName is the tar's: the lines from it to its sha256.
PINNED := sed -n '/fileName: "$(notdir $(ASR_TAR))"/,/sha256:/p' $(STORE)
PINNED_SHA := $(shell $(PINNED) | sed -n 's/.*sha256: "\([0-9a-f]*\)".*/\1/p')
PINNED_BYTES := $(shell $(PINNED) | sed -n 's/.*expectedBytes: \([0-9_]*\).*/\1/p' | tr -d _)

# The speaker models (docs/meetings.md 8.2): the offline diarizer's files at
# the Hugging Face revision FluidAudio pins (Sources/FluidAudio/ModelNames.swift,
# Repo.diarizer.revision) and Nemotron 3 Diarization's, mirrored to typeme.it
# in one tar so the app never fetches from Hugging Face and gets exactly the
# files that were tested.
DIARIZER_REVISION ?= df2625ac79a7ac6b65ad868fee6d80f320da4232
# Nemotron 3 Diarization's CoreML conversion of the general-access checkpoint
# (FluidAudio's ModelNames.Nemotron3.weightsVersion ga-2026-09-23).
NEMOTRON_DIARIZER_REVISION ?= 25a90f97f254428d4b30374b76af9c74fdee8327
DIARIZER_TAR := build/diarizer/speaker-models-$(shell echo $(DIARIZER_REVISION) | cut -c1-8)-$(shell echo $(NEMOTRON_DIARIZER_REVISION) | cut -c1-8).tar
DIARIZER_STORE := TypeMeIt/Meetings/DiarizerModelStore.swift
DIARIZER_PINNED_SHA := $(shell sed -n 's/.*let sha256 = "\([0-9a-f]*\)".*/\1/p' $(DIARIZER_STORE))
DIARIZER_PINNED_BYTES := $(shell sed -n 's/.*let expectedBytes: Int64 = \([0-9_]*\).*/\1/p' $(DIARIZER_STORE) | tr -d _)

.DEFAULT_GOAL := help
.PHONY: help site-shots fresh-install fresh-install-restore asr-model asr-model-sums asr-model-verify asr-model-publish asr-model-verify-url eval meeting-eval asr-eval asr-eval-test model-trials bench \
	diarizer-model diarizer-model-sums diarizer-model-verify diarizer-model-publish diarizer-model-verify-url

help:
	@sed -n 's/^#   //p' Makefile

# Empty data dir (the speech model downloads again) and empty dev preferences.
# SKIP_BUILD=1 launches the last build; STEP=globeKey opens onboarding on that
# step; PERMISSIONS=reset revokes the dev
# app's grants too.
fresh-install:
	Scripts/fresh-install.sh

# The meeting, hooks and insights shots on typeme.it, from a seeded store
# (Scripts/store/app/meeting.py). Refuses while a dev instance runs: it may be
# recording, and the capture launches its own. Keep the mouse and keyboard off
# while it runs.
site-shots:
	@! pgrep -fil "type me it dev.app/Contents/MacOS" || { echo "quit the running dev app first"; exit 1; }
	DEVELOPMENT_TEAM=Z28DW76Y3W xcodegen generate
	xcodebuild -project TypeMeIt.xcodeproj -scheme TypeMeIt -configuration Debug -derivedDataPath /tmp/typemeit-dd build \
		'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$$(inherited) Diarizer' -quiet
	python3 Scripts/store/app/meeting.py

fresh-install-restore:
	Scripts/fresh-install.sh restore

# A file target, so a second run does not refetch several hundred MB.
$(ASR_TAR):
	Scripts/asr-model.sh $(MODEL) $(ASR_REVISION) build/asr

asr-model: $(ASR_TAR)

asr-model-sums: $(ASR_TAR)
	@echo '            fileName: "$(notdir $(ASR_TAR))",'
	@echo '            expectedBytes: '$$(wc -c < $(ASR_TAR) | tr -d ' ')','
	@echo '            sha256: "'$$(shasum -a 256 $(ASR_TAR) | cut -d' ' -f1)'",'

asr-model-verify: $(ASR_TAR)
	@sha=$$(shasum -a 256 $(ASR_TAR) | cut -d' ' -f1); \
	bytes=$$(wc -c < $(ASR_TAR) | tr -d ' '); \
	if [ "$$sha" != "$(PINNED_SHA)" ] || [ "$$bytes" != "$(PINNED_BYTES)" ]; then \
		echo "$(ASR_TAR) is not the file $(STORE) pins."; \
		echo "  built  $$sha  $$bytes bytes"; \
		echo "  pinned $(PINNED_SHA)  $(PINNED_BYTES) bytes"; \
		echo "Run 'make asr-model-sums' and update $(STORE) before publishing."; \
		exit 1; \
	fi; \
	echo "$$sha matches $(STORE)"

# Verified first: uploading a file the app will reject wastes the upload and
# leaves a download that cannot be installed.
asr-model-publish: asr-model-verify
	$(R2_PUT) models/$(notdir $(ASR_TAR)) $(ASR_TAR) application/x-tar "$(IMMUTABLE)"
	@echo "$(MODELS_URL)/$(notdir $(ASR_TAR))"

# The upload is hundreds of MB over the wire and nothing else checks it landed intact.
asr-model-verify-url:
	@url="$(MODELS_URL)/$(notdir $(ASR_TAR))"; \
	echo "$$url"; \
	sha=$$(curl -fsSL "$$url" | shasum -a 256 | cut -d' ' -f1); \
	if [ "$$sha" != "$(PINNED_SHA)" ]; then \
		echo "the published asset hashes to $$sha, not $(PINNED_SHA)"; \
		exit 1; \
	fi; \
	echo "$$sha matches $(STORE)"

# The clean-up prompt, scored through the app's own PostProcessor. Needs a Mac
# with Apple Intelligence on.
eval:
	Scripts/cleanup-eval/run.sh

# Meeting summaries and titles on written test meetings, through the app's own
# MeetingSummary. Needs a Mac with Apple Intelligence on.
meeting-eval:
	Scripts/meeting-eval/run.sh

# Speech models and diarizers scored against an AssemblyAI reference whose
# disagreements were hand-checked, e.g. make asr-eval ARGS="run shipped".
asr-eval:
	python3 Scripts/asr-eval/asr_eval.py $(ARGS)

asr-eval-test:
	cd Scripts/asr-eval && python3 -m unittest discover -s tests

# docs/model-trials.json is the trial log; this writes the Markdown table and
# the web page from it.
model-trials:
	python3 Scripts/model-trials.py

$(DIARIZER_TAR):
	Scripts/diarizer-model.sh $(DIARIZER_REVISION) $(NEMOTRON_DIARIZER_REVISION) build/diarizer

diarizer-model: $(DIARIZER_TAR)

diarizer-model-sums: $(DIARIZER_TAR)
	@echo '    nonisolated static let fileName = "$(notdir $(DIARIZER_TAR))"'
	@echo '    nonisolated static let expectedBytes: Int64 = '$$(wc -c < $(DIARIZER_TAR) | tr -d ' ')
	@echo '    nonisolated static let sha256 = "'$$(shasum -a 256 $(DIARIZER_TAR) | cut -d' ' -f1)'"'

diarizer-model-verify: $(DIARIZER_TAR)
	@sha=$$(shasum -a 256 $(DIARIZER_TAR) | cut -d' ' -f1); \
	bytes=$$(wc -c < $(DIARIZER_TAR) | tr -d ' '); \
	if [ "$$sha" != "$(DIARIZER_PINNED_SHA)" ] || [ "$$bytes" != "$(DIARIZER_PINNED_BYTES)" ]; then \
		echo "$(DIARIZER_TAR) is not the file $(DIARIZER_STORE) pins."; \
		echo "  built  $$sha  $$bytes bytes"; \
		echo "  pinned $(DIARIZER_PINNED_SHA)  $(DIARIZER_PINNED_BYTES) bytes"; \
		echo "Run 'make diarizer-model-sums' and update $(DIARIZER_STORE) before publishing."; \
		exit 1; \
	fi; \
	echo "$$sha matches $(DIARIZER_STORE)"

diarizer-model-publish: diarizer-model-verify
	$(R2_PUT) models/$(notdir $(DIARIZER_TAR)) $(DIARIZER_TAR) application/x-tar "$(IMMUTABLE)"
	@echo "$(MODELS_URL)/$(notdir $(DIARIZER_TAR))"

diarizer-model-verify-url:
	@url="$(MODELS_URL)/$(notdir $(DIARIZER_TAR))"; \
	echo "$$url"; \
	sha=$$(curl -fsSL "$$url" | shasum -a 256 | cut -d' ' -f1); \
	if [ "$$sha" != "$(DIARIZER_PINNED_SHA)" ]; then \
		echo "the published asset hashes to $$sha, not $(DIARIZER_PINNED_SHA)"; \
		exit 1; \
	fi; \
	echo "$$sha matches $(DIARIZER_STORE)"
