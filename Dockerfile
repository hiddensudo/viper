
  FROM debian:bookworm-slim

  RUN apt-get update && \
      apt-get install -y --no-install-recommends \
          which \
          sed \
          make \
          binutils \
          build-essential \
          diffutils \
          gcc \
          g++ \
          bash \
          patch \
          gzip \
          bzip2 \
          perl \
          python3 \
          openssl \
          tar \
          cpio \
          unzip \
          rsync \
          file \
          bc \
          findutils \
          util-linux \
          gawk \
          ca-certificates \
      && rm -rf /var/lib/apt/lists/*

  WORKDIR /workspace

  CMD ["bash"]