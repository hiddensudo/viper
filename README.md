# viper

Buildroot-based Linux image for Raspberry Pi Zero 2 W.

## Build locally

Install Docker Engine, allow your user to access it, and initialize Buildroot:

```sh
git submodule update --init --recursive
./build.sh --build-only                 # standard image, built in Docker
./build.sh --debug --build-only         # debug image, built in Docker
./build.sh --clean --build-only         # clean standard build, keep downloads
./build.sh --clean --debug --build-only # clean debug build, keep downloads
```

Run the first build after switching from a native build with `--clean` so host
build products are not reused inside Debian. By default the scripts preserve
incremental build output, but a clean build is recommended after configuration
or dependency changes.

Without `--build-only`, the script builds in Docker, then flashes on the host.
`--flash-only` flashes an existing image without requiring Docker. Host Wi-Fi
scanning is preserved when `nmcli` is available. Wi-Fi selection and passwords
are read interactively inside the build container; passwords are never supplied
as Docker arguments or environment variables. Images are owned by your host UID
and are written to `images/sdcard.img` or `images/sdcard-debug.img`.

The Dockerfile contains all Buildroot dependencies. Docker reuses dependency
layers, and downloaded sources persist in
`${XDG_CACHE_HOME:-$HOME/.cache}/viper/dl` outside the checkout. Set
`VIPER_DOWNLOAD_DIR` to override that location. The build container runs as your
UID/GID, without devices or a Docker socket. Ctrl+C stops and removes it.

Existing downloads from the previous project name are reused automatically via
a directory symlink. The legacy `ZERO2W_DOWNLOAD_DIR` override is still accepted;
`VIPER_DOWNLOAD_DIR` takes priority when both are set. No cache move is required.

## Continuous integration

Workflows run on pushes to `main`, pull requests, and manual runs:

- **Build images** uses the Linux x64 self-hosted runner labelled
  `viper-builder`. Standard and debug builds run sequentially in Docker, with
  independent results. Each job performs a clean complete build and verifies
  that the SD card image is nonempty. Fork PRs are skipped by this workflow.
- **Tests** runs all Python `unittest` tests under `tests/` on GitHub-hosted Ubuntu.
  Its Docker smoke job builds the dependency image and checks the pinned
  Buildroot's host prerequisites without compiling a complete image. Integration
  tests stub Docker/build commands and do not boot a Raspberry Pi.

Builds use disposable CI credentials and do not need an attached SD card. Any
failed build command or test fails its job. New commits cancel older runs for
the same ref. Logs and statuses appear on GitHub; image artifacts stay on the
runner PC, with the latest successful image of each variant saved outside the
checkout.

CI images are saved under `$HOME/.local/share/viper/images`. Existing image
storage from the previous project name is also reused via a directory symlink.
The runner service account and service name do not need to change; the runner
needs the `viper-builder` label. The old label can remain for older workflow runs.

Run tests locally without Docker:

```sh
git submodule update --init --recursive
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s tests -p 'test_*.py' -v
```
