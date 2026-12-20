# omnivoice-tts

OmniVoice — an open 646-language zero-shot TTS model (Qwen3-0.6B diffusion backbone, voice cloning + voice design) — packed as a small self-contained Docker image with an **OpenAI-compatible HTTP API**, built for a CUDA GPU (tested target: RTX 3060 12 GB on Unraid).

- Powered by [omnivoice.cpp](https://github.com/ServeurpersoCom/omnivoice.cpp) (GGML, CUDA) — no Python, no PyTorch at runtime.
- **Q8_0** weights (~945 MB total, base + codec) baked into the image; no download on first start.
- Bundled cloned voice **`lucija`** (Lithuanian female, middle-aged, low pitch) pre-registered at startup. Voice cloning from any WAV/RVQ works through the API.
- One small patch over upstream (`patches/0001-tts-server-steps.patch`): adds `--steps` to `tts-server` so decode steps are tunable (16 steps is the tested sweet spot; upstream runs 32).

## Quick start

### Unraid (Docker tab → Add Container)

| Field | Value |
|---|---|
| Repository | `ghcr.io/mntsb/omnivoice-tts:latest` |
| Network | bridge |
| Port | `8080` → container `8080` |
| Extra Parameters | `--runtime=nvidia` |
| Variable | `NVIDIA_VISIBLE_DEVICES` = `all` (or the GPU UUID) |
| Restart policy | unless-stopped |

Optional variables: `TTS_STEPS` (default `16`), `TTS_LANG` (default `lt`), `TTS_DEVICE` (default `CUDA0`), `VOICE_NAME` (default `lucija`).

### docker / compose

```bash
docker run -d --name omnivoice-tts --restart unless-stopped \
  --gpus all -p 8080:8080 \
  ghcr.io/mntsb/omnivoice-tts:latest
```

`docker-compose.yml` in this repo carries the same settings (NVIDIA device reservation).

## API

Base URL: `http://<host>:8080`. Streaming `pcm` is s16le 24 kHz mono; `response_format: "wav"` returns a RIFF file.

```bash
# Synthesize with the bundled voice
curl -s -X POST http://localhost:8080/v1/audio/speech \
  -H 'Content-Type: application/json' \
  -d '{"input":"Labas, tai dirbtinio intelekto balsas.","voice":"lucija","language":"lt","response_format":"wav"}' \
  -o out.wav

# List voices / health
curl -s http://localhost:8080/v1/audio/voices
curl -s http://localhost:8080/health
```

### Register your own cloned voice

Two payload shapes, both `POST /v1/audio/voices` (re-registering a name replaces it):

```bash
# from a WAV (5-15 s clean speech) — encoded server-side
curl -s -X POST http://localhost:8080/v1/audio/voices \
  -H 'Content-Type: application/json' \
  -d "{\"name\":\"myvoice\",\"ref_text\":\"<transcript of the clip>\",\"wav_b64\":\"$(base64 -w0 ref.wav)\"}"

# from pre-encoded codes — must match the server's codec quantisation (Q8_0 here)
# docker exec omnivoice-tts /opt/omnivoice/bin/omnivoice-codec \
#   --model /opt/omnivoice/models/omnivoice-tokenizer-Q8_0.gguf -i /data/ref.wav
curl -s -X POST http://localhost:8080/v1/audio/voices \
  -H 'Content-Type: application/json' \
  -d "{\"name\":\"myvoice\",\"ref_text\":\"<transcript>\",\"rvq_b64\":\"$(base64 -w0 ref.rvq)\"}"

# delete
curl -s -X DELETE http://localhost:8080/v1/audio/voices/myvoice
```

Request fields: `input` (text), `voice` (registered name; omit for voice design via `instructions`), `language` (e.g. `lt`, `en`), `response_format` (`wav` | `pcm`), `instructions` (voice design, e.g. `female, middle-aged, low pitch`), `seed`.

Mixed-language text: English words inside a `language=lt` request are read with Lithuanian phonetics. Split by sentence and send `language=lt` / `language=en` per request when correct English pronunciation matters (the server is FIFO-serialized, so parallel requests just queue).

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `TTS_QUANT` | `Q8_0` | Must match the GGUF quant baked into the image (`Q8_0`). |
| `TTS_LANG` | `lt` | Default language for requests that omit one. |
| `TTS_STEPS` | `16` | MaskGIT decode steps (16 = tested quality/time sweet spot; 32 = upstream default). |
| `TTS_DEVICE` | `CUDA0` | `CUDA0`, `Vulkan0`, `CPU`, ...; empty = autodetect. |
| `TTS_PORT` | `8080` | Listen port. |
| `VOICE_NAME` | `lucija` | Name for the bundled voice registered at startup. |
| `VOICE_RVQ` / `VOICE_TEXT` | bundled files | Override or point elsewhere (empty path disables auto-register). |

## Performance (measured)

CPU reference (4 cores, VM, 16 steps, ~4 s Lithuanian sentence): **~73 s** (RTF ≈ 18) with Q8_0. GPU (RTX 3060 12 GB, CUDA) is the intended target and is expected to be an order of magnitude faster; Q8_0 weights use well under 1 GB of the 12 GB VRAM. Decode steps dominate runtime: 16 steps ≈ 2x faster than 32. Quantisation: Q4_K_M was tested on CPU and sounds noticeably degraded — stick to Q8_0. Fewer than 16 steps produced audible glitches in listening tests even when ASR still scored 100%.

## Build

Image is built in GitHub Actions (`.github/workflows/docker.yml`) and pushed to `ghcr.io/mntsb/omnivoice-tts`.

Local build args: `CUDA_ARCH` (default `86`), `OMNI_COMMIT` (upstream omnivoice.cpp pin), `QUANT` (default `Q8_0`), `GGUF_REV` (Hugging Face model pin).

## Credits and licenses

- [omnivoice.cpp](https://github.com/ServeurpersoCom/omnivoice.cpp) — MIT (C++/GGML port and `tts-server`).
- [OmniVoice](https://huggingface.co/k2-fsa/OmniVoice) — model by Xiaomi / k2-fsa. The official model card licenses the **pre-trained weights CC-BY-NC** (non-commercial); `omnivoice.cpp`'s README says Apache 2.0 for the upstream model — the model card is authoritative. For personal use this is fine; do not use it commercially without checking with upstream.
- [OmniVoice-GGUF](https://huggingface.co/Serveurperso/OmniVoice-GGUF) — GGUF quantisations.
- This repo's glue (Dockerfile, entrypoint, patch) — MIT, see `LICENSE`.
