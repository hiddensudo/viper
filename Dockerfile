FROM debian:bookworm-slim

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
        bash bc binutils build-essential bzip2 ca-certificates cpio diffutils \
        file findutils gawk git gzip libncurses-dev make openssl patch perl \
        python3 rsync sed tar unzip util-linux wget which xz-utils \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /workspace
CMD ["bash"]
