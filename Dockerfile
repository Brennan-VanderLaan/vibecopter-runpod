FROM ubuntu:22.04@sha256:076e7bf82319619f28dd0aa9c02ab34b055ad37100395b4f49a2ffba04fb5e11 AS runtime

ARG DEBIAN_FRONTEND=noninteractive

# NVIDIA's host driver is injected by the container runtime, never installed here.
ENV NVIDIA_VISIBLE_DEVICES=all \
    NVIDIA_DRIVER_CAPABILITIES=compute,utility,graphics,video,display \
    LANG=C.UTF-8 LC_ALL=C.UTF-8 PYTHONUNBUFFERED=1
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git git-lfs openssh-server rsync unzip zip zstd xz-utils \
      build-essential clang lld cmake ninja-build ccache pkg-config gdb strace \
      python3 python3-pip python3-venv python3-numpy python3-pil python3-cryptography \
      libvulkan1 vulkan-tools mesa-vulkan-drivers libgl1 libegl1 libglx0 \
      libsdl2-2.0-0 libasound2 libpulse0 libnss3 libnspr4 libgbm1 \
      libx11-6 libxext6 libxrandr2 libxi6 libxcursor1 libxinerama1 libxss1 libxtst6 \
      libgtk-3-0 libatk-bridge2.0-0 libdrm2 libxkbcommon0 libglu1-mesa \
      ffmpeg fonts-dejavu-core xvfb xauth x11-utils procps util-linux \
    && dpkg-query -W > /opt-image-packages.txt \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --create-home --uid 1000 --shell /bin/bash tester \
    && passwd -d tester \
    && mkdir -p /run/sshd /opt/vibecopter /workspace \
    && rm -f /etc/ssh/ssh_host_* \
    && printf '%s\n' \
      'Port 22' 'ListenAddress 0.0.0.0' 'HostKey /etc/ssh/ssh_host_ed25519_key' \
      'PermitRootLogin prohibit-password' 'PasswordAuthentication no' \
      'KbdInteractiveAuthentication no' 'PubkeyAuthentication yes' \
      'PermitEmptyPasswords no' 'UsePAM yes' 'AllowUsers root tester' \
      'Subsystem sftp internal-sftp' > /etc/ssh/sshd_config

COPY --chmod=755 entrypoint.sh /usr/local/bin/testbox-entrypoint
RUN ln -s /usr/local/bin/testbox-entrypoint /start.sh
COPY --chmod=755 run-game /usr/local/bin/run-game
COPY --chmod=755 probe.py runner.py /opt/vibecopter/
COPY tests /opt/vibecopter/tests
EXPOSE 22
WORKDIR /workspace
ENTRYPOINT ["testbox-entrypoint"]
CMD ["serve"]

# Public build/test variant. Private engine, source and warm artifacts belong in
# a separate private image; /opt survives RunPod's /workspace volume mount.
FROM runtime AS build-tools
RUN apt-get update && apt-get install -y --no-install-recommends \
      pigz psmisc file binutils libicu-dev libatk1.0-0 libatspi2.0-0 libwayland-server0 \
      xdg-utils xdg-user-dirs desktop-file-utils \
    && dpkg-query -W > /opt-image-packages.txt \
    && rm -rf /var/lib/apt/lists/*
ARG UE_SDK_NAME=v22_clang-16.0.6-centos7
ARG UE_SDK_SHA256=ee7888e5e4209402c8d795fbec91a238ecd5de0d284422f77c5adfc0d15929be
RUN mkdir -p /opt/ef-build/sdk \
    && curl --fail --location --retry 3 \
       "https://cdn.unrealengine.com/Toolchain_Linux/native-linux-${UE_SDK_NAME}.tar.gz" -o /tmp/ue-sdk.tar.gz \
    && printf '%s  %s\n' "$UE_SDK_SHA256" /tmp/ue-sdk.tar.gz | sha256sum -c - \
    && tar -xzf /tmp/ue-sdk.tar.gz --no-same-owner -C /opt/ef-build/sdk \
    && rm /tmp/ue-sdk.tar.gz \
    && printf '%s\n' "$UE_SDK_SHA256" > /opt/ef-build/sdk-archive.sha256
ENV LINUX_MULTIARCH_ROOT=/opt/ef-build/sdk/v22_clang-16.0.6-centos7 \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
COPY --chmod=755 build_probe.py /opt/vibecopter/build_probe.py

# Revision is deliberately applied after costly dependency layers, so source
# updates reuse apt/SDK layers rather than downloading them on every CI run.
FROM build-tools AS buildtest
ARG SOURCE_REVISION=local
LABEL org.opencontainers.image.source="https://github.com/Brennan-VanderLaan/vibecopter-runpod" \
      org.opencontainers.image.title="Vibecopter build and validation tools" \
      org.opencontainers.image.description="Pinned Linux build SDK, SSH and Vulkan test dependencies; private engine supplied separately" \
      org.opencontainers.image.revision="${SOURCE_REVISION}"
RUN printf '%s\n' "${SOURCE_REVISION}" > /opt/vibecopter/image-revision \
    && python3 /opt/vibecopter/build_probe.py --write-manifest

# Preserve the existing default test-box image and its publication tags.
FROM runtime AS testbox
ARG SOURCE_REVISION=local
LABEL org.opencontainers.image.source="https://github.com/Brennan-VanderLaan/vibecopter-runpod" \
      org.opencontainers.image.title="Vibecopter Linux test box" \
      org.opencontainers.image.description="RunPod SSH development and native Vulkan test environment; no game or Unreal Engine included" \
      org.opencontainers.image.revision="${SOURCE_REVISION}"
RUN printf '%s\n' "${SOURCE_REVISION}" > /opt/vibecopter/image-revision
