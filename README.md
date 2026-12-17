# Raspberry Pi Zero 2 W Buildroot image

## Continuous integration

Two GitHub Actions workflows run on pushes to `main`, pull requests, and manual
runs:

- **Build images** runs `./build.sh --build-only` and
  `./build.sh --debug --build-only` in separate jobs on Ubuntu 24.04. Each job
  starts from a clean checkout of the pinned Buildroot submodule, installs host
  dependencies, builds the complete SD card image, and checks that it is nonempty.
  Any failed command fails the job. Builds use disposable CI Wi-Fi and login
  credentials; they do not require repository secrets or an attached SD card.
- **Tests** discovers and runs all Python `unittest` tests under `tests/`.
  A failed test fails the job. These integration tests use command stubs;
  they do not boot a Raspberry Pi.

New pushes cancel older runs for the same branch. The standard and debug builds
run independently so a failure in one does not cancel the other. Build output
is visible in the Actions logs; generated images are not uploaded as artifacts.

To run the tests locally:

```sh
git submodule update --init --recursive
python3 -m unittest discover -s tests -p 'test_*.py' -v
```
