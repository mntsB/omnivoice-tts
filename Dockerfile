# syntax=docker/dockerfile:1
# omnivoice-tts: OmniVoice (Qwen3-0.6B diffusion TTS, 646 languages, voice cloning)
# served as an OpenAI-compatible HTTP API via omnivoice.cpp (GGML, CUDA).

ARG CUDA_TAG=12.8.1
ARG UBUNTU_TAG=24.04

# ---------------------------------------------------------------- build stage
FROM nvidia/cuda:${CUDA_TAG}-devel-ubuntu${UBUNTU_TAG} AS build

ARG OMNI_COMMIT=c86095415d1b5d7983f8892799e0992a9dbce5e9
# RTX 3060 = sm_86. Override for other cards, e.g. --build-arg CUDA_ARCH="75;80;86;89"
ARG CUDA_ARCH=86

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates git cmake build-essential \
    && rm -rf /var/lib/apt/lists/*

RUN git clone https://github.com/ServeurpersoCom/omnivoice.cpp.git /src \
    && cd /src \
    && git checkout "${OMNI_COMMIT}" \
    && git submodule update --init --recursive

# Adds --steps to tts-server so the decode-step count is controllable from the
# CLI/env (upstream defaults to 32 and exposes no flag on the server).
COPY patches/0001-tts-server-steps.patch /tmp/
RUN cd /src && git apply /tmp/0001-tts-server-steps.patch

# libcuda.so driver is not present in the devel image (only the stub under
# stubs/). ld resolves the DT_NEEDED "libcuda.so.1" by file name, so the stub
# must also exist under that name or ggml's VMM symbols stay undefined when
# linking executables.
RUN ln -sf /usr/local/cuda/lib64/stubs/libcuda.so /usr/local/cuda/lib64/stubs/libcuda.so.1
RUN test -f /usr/local/cuda/lib64/stubs/libcuda.so.1
RUN cmake -S /src -B /src/build \
        -DGGML_CUDA=ON \
        -DGGML_CUDA_NO_VMM=ON \
        -DGGML_NATIVE=OFF \
        -DCMAKE_CUDA_COMPILER=/usr/local/cuda/bin/nvcc \
        -DCMAKE_CUDA_ARCHITECTURES="${CUDA_ARCH}" \
        -DCMAKE_EXE_LINKER_FLAGS="-L/usr/local/cuda/lib64/stubs" \
        -DCMAKE_SHARED_LINKER_FLAGS="-L/usr/local/cuda/lib64/stubs" \
    && cmake --build /src/build -j"$(nproc)" --target tts-server omnivoice-codec omnivoice-tts

# ggml builds shared libs; the binaries link to them at runtime, so collect
# every lib*.so* the build produced (libggml, libggml-base, libggml-cpu, libggml-cuda).
RUN mkdir -p /out/lib && cp -a /src/build/lib*.so* /out/lib/ && ls -la /out/lib

# -------------------------------------------------------------- runtime stage
FROM nvidia/cuda:${CUDA_TAG}-runtime-ubuntu${UBUNTU_TAG} AS runtime

ARG QUANT=Q8_0
ARG GGUF_REV=017094167b5c9ed565a5076ac9b3b93c5ecf5c73

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl libgomp1 coreutils \
    && rm -rf /var/lib/apt/lists/*

COPY --from=build /src/build/tts-server /src/build/omnivoice-codec /src/build/omnivoice-tts /opt/omnivoice/bin/
COPY --from=build /out/lib/ /opt/omnivoice/lib/
ENV LD_LIBRARY_PATH=/opt/omnivoice/lib:/usr/local/nvidia/lib:/usr/local/nvidia/lib64

RUN mkdir -p /opt/omnivoice/models /opt/omnivoice/voices \
    && curl -fsSL -o "/opt/omnivoice/models/omnivoice-base-${QUANT}.gguf" \
        "https://huggingface.co/Serveurperso/OmniVoice-GGUF/resolve/${GGUF_REV}/omnivoice-base-${QUANT}.gguf" \
    && curl -fsSL -o "/opt/omnivoice/models/omnivoice-tokenizer-${QUANT}.gguf" \
        "https://huggingface.co/Serveurperso/OmniVoice-GGUF/resolve/${GGUF_REV}/omnivoice-tokenizer-${QUANT}.gguf"

COPY entrypoint.sh /opt/omnivoice/entrypoint.sh
COPY voices/ /opt/omnivoice/voices/
RUN chmod +x /opt/omnivoice/entrypoint.sh

ENV TTS_QUANT=${QUANT} \
    TTS_LANG=lt \
    TTS_STEPS=16 \
    TTS_PORT=8080 \
    TTS_DEVICE=CUDA0 \
    VOICE_NAME=lucija

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=120s --retries=3 \
    CMD curl -fsS "http://127.0.0.1:${TTS_PORT}/health" || exit 1

ENTRYPOINT ["/opt/omnivoice/entrypoint.sh"]
