#!/bin/bash
# Start omnivoice.cpp tts-server, wait for health, register the bundled cloned
# voice, then stay in the foreground for the server process.
set -euo pipefail

BIN=/opt/omnivoice/bin
MODELS=/opt/omnivoice/models
VOICES=/opt/omnivoice/voices

QUANT="${TTS_QUANT:-Q8_0}"
PORT="${TTS_PORT:-8080}"
LANG_CODE="${TTS_LANG:-lt}"
STEPS="${TTS_STEPS:-16}"
DEVICE="${TTS_DEVICE-CUDA0}"   # set TTS_DEVICE="" to let omnivoice.cpp autodetect
VOICE_NAME="${VOICE_NAME:-lucija}"
VOICE_RVQ="${VOICE_RVQ:-$VOICES/lucija.rvq}"
VOICE_TEXT="${VOICE_TEXT:-$VOICES/lucija.txt}"

MODEL="$MODELS/omnivoice-base-${QUANT}.gguf"
CODEC="$MODELS/omnivoice-tokenizer-${QUANT}.gguf"

[ -f "$MODEL" ] || { echo "[entrypoint] missing model: $MODEL" >&2; exit 1; }
[ -f "$CODEC" ] || { echo "[entrypoint] missing codec: $CODEC" >&2; exit 1; }

ARGS=(--model "$MODEL" --codec "$CODEC" --host 0.0.0.0 --port "$PORT" --lang "$LANG_CODE" --steps "$STEPS")
if [ -n "$DEVICE" ]; then
    ARGS+=(--device "$DEVICE")
fi

echo "[entrypoint] tts-server: quant=${QUANT} steps=${STEPS} lang=${LANG_CODE} device=${DEVICE:-auto} port=${PORT}"
"$BIN/tts-server" "${ARGS[@]}" &
SERVER_PID=$!
trap 'kill -TERM "$SERVER_PID" 2>/dev/null || true' TERM INT

for _ in $(seq 1 120); do
    if curl -fsS "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
        break
    fi
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
        echo "[entrypoint] tts-server exited during startup" >&2
        exit 1
    fi
    sleep 1
done

if [ -f "$VOICE_RVQ" ] && [ -f "$VOICE_TEXT" ]; then
    rvq_b64="$(base64 -w0 "$VOICE_RVQ")"
    ref_text="$(cat "$VOICE_TEXT")"
    printf '{"name":"%s","ref_text":"%s","rvq_b64":"%s"}' \
        "$VOICE_NAME" "$ref_text" "$rvq_b64" > /tmp/voice_register.json
    if curl -fsS -X POST "http://127.0.0.1:${PORT}/v1/audio/voices" \
            -H 'Content-Type: application/json' \
            --data-binary @/tmp/voice_register.json >/dev/null; then
        echo "[entrypoint] registered cloned voice '${VOICE_NAME}'"
    else
        echo "[entrypoint] WARNING: could not register voice '${VOICE_NAME}'" >&2
    fi
fi

wait "$SERVER_PID"
