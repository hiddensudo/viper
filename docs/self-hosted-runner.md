# Linux self-hosted runner

The runner is a Linux service. Only image builds use it; tests and the short
Docker environment check run on GitHub-hosted Ubuntu. Buildroot dependencies
are installed inside the build image, not on the host.

## Prerequisites

Use an x86-64 Linux PC with Docker Engine, Git, Bash, and sufficient free disk
space for two Buildroot outputs. The Bootlin external toolchain in this project
requires an x86-64 build host. Install GitHub CLI (`gh`) and authenticate as the
repository owner on your normal account. The separate service account does not
need a GitHub CLI login or your personal SSH keys.

```sh
uname -m                 # expected: x86_64
docker info              # Docker Engine must be running
gh auth status
```

Install Docker Engine for your distribution if needed:
<https://docs.docker.com/engine/install/>.

## Before registering a runner on this public repository

In repository **Settings → Actions → General → Fork pull request workflows**, set
approval to **Require approval for all outside collaborators**. Review workflow
changes before approving any external PR. The committed build workflow skips
fork PRs, but that condition alone is not a security boundary: an external PR can
also propose workflow changes.

The service account has Docker access, which is effectively root access to the
host. The build container has no Docker socket, host devices, or personal home
directory mounted, but the runner itself executes workflow steps on the host.
For untrusted contributors, a disposable dedicated VM is preferable to a personal
workstation. Do not register additional runners on this PC with the same label
if builds must never overlap.

## Create a dedicated account

Run these commands as your normal Linux user:

```sh
id zero2w-ci >/dev/null 2>&1 || sudo useradd --create-home --shell /bin/bash zero2w-ci
sudo usermod --append --groups docker zero2w-ci
sudo -Hu zero2w-ci docker info
sudo install -d -m 700 -o zero2w-ci -g zero2w-ci /home/zero2w-ci/actions-runner
```

## Download and verify the official runner

This pins the official Linux x64 runner v2.339.1. The service updates the runner
application automatically after registration. Run as your normal user:

```sh
runner_download=$(mktemp -d)
gh release download v2.339.1 --repo actions/runner \
  --pattern actions-runner-linux-x64-2.339.1.tar.gz --dir "$runner_download"
printf '54f810059f43463d2caf9d57fec2fc04fab8f57fd207c6d77be57ff7f07ba11f  %s\n' \
  "$runner_download/actions-runner-linux-x64-2.339.1.tar.gz" | sha256sum --check -
sudo tar -xzf "$runner_download/actions-runner-linux-x64-2.339.1.tar.gz" \
  -C /home/zero2w-ci/actions-runner
sudo chown -R zero2w-ci:zero2w-ci /home/zero2w-ci/actions-runner
rm -- "$runner_download/actions-runner-linux-x64-2.339.1.tar.gz"
rmdir -- "$runner_download"
```

If registration reports missing runner runtime libraries, use GitHub's bundled
installer on a supported distribution, then retry registration. These are the
runner's own runtime requirements; the build toolchain remains in Docker:

```sh
sudo /home/zero2w-ci/actions-runner/bin/installdependencies.sh
```

## Register and start the service

The short-lived registration token stays in your terminal; do not paste it into
chat or commit it. Run as your normal user:

```sh
runner_token=$(gh api --method POST \
  repos/hiddensudo/zero2w-buildroot/actions/runners/registration-token --jq .token)
sudo -Hu zero2w-ci bash -c 'cd /home/zero2w-ci/actions-runner && ./config.sh "$@"' runner-config \
  --unattended --url https://github.com/hiddensudo/zero2w-buildroot \
  --token "$runner_token" --name zero2w-local \
  --labels zero2w-builder --work _work
unset runner_token
sudo bash -c 'cd /home/zero2w-ci/actions-runner && ./svc.sh install zero2w-ci && ./svc.sh start && ./svc.sh status'
```

Register **one** runner service on this PC. It handles one job at a time, and the
workflow also sets `max-parallel: 1` for standard/debug builds. Each job uses
`--clean`, retaining only the download cache between clean compilations. A failed
variant does not cancel the other variant.

The PC must be awake and connected to the internet. The runner makes outbound
connections to GitHub; no inbound port forwarding is needed. If it is offline,
build jobs wait in the queue. Tests continue on GitHub.

## Files and caches

For this service account:

- Downloads: `/home/zero2w-ci/.cache/zero2w-buildroot/dl`.
- Latest successful standard and debug images:
  `/home/zero2w-ci/.local/share/zero2w-buildroot/images/`.
- Each image has an adjacent `.commit` file identifying its commit. These are
  disposable CI images with the example credentials visible in the workflow.
- Docker keeps the dependency image layers. They are reused until the Dockerfile
  changes. Build sources and passwords are excluded from its build context.

The first run downloads the Debian image, installs build dependencies in Docker,
and downloads Buildroot sources. Subsequent runs reuse these caches. The two
full compilations are still independent and sequential.

Runner output is separate from your ordinary working checkout. Do not build
manually inside the runner's `_work` directory.

## Run, retry, or cancel

Run these on your normal account with authenticated `gh`. `RUN_ID` is a numeric ID
from the list command; replace it before running the other examples.

```sh
gh run list --repo hiddensudo/zero2w-buildroot --workflow build.yml
gh run rerun RUN_ID --failed --repo hiddensudo/zero2w-buildroot
gh run rerun RUN_ID --repo hiddensudo/zero2w-buildroot
gh run cancel RUN_ID --repo hiddensudo/zero2w-buildroot
```

A rerun uses the original commit and workflow, so rerunning an old hosted build
will not move it to your PC. To test the updated workflow before merging this PR:

```sh
gh workflow run build.yml --ref github-actions-ci --repo hiddensudo/zero2w-buildroot
```

After merging, replace `github-actions-ci` with `main`. GitHub requires a workflow
with `workflow_dispatch` to exist on the default branch before manual dispatch is
available. If it has not been merged yet, the PR event already queues its builds;
you can also rerun that updated PR run once the runner is online.

In the GitHub UI, use **Actions → run → Re-run failed jobs / Re-run all jobs /
Cancel workflow**. Locally, Ctrl+C stops the build. The wrapper removes its
container on INT/TERM/exit; the workflow has a final cleanup step as well. Forced
machine shutdown or SIGKILL cannot run shell cleanup; to remove a leftover
container, list the project containers and remove only the selected name:

```sh
docker ps -a --filter label=zero2w.ci-job
docker rm --force CONTAINER_NAME
```

Manage the runner service independently:

```sh
sudo bash -c 'cd /home/zero2w-ci/actions-runner && ./svc.sh status'
sudo bash -c 'cd /home/zero2w-ci/actions-runner && ./svc.sh stop'
sudo bash -c 'cd /home/zero2w-ci/actions-runner && ./svc.sh start'
```

Stop or cancel an active job before stopping the runner service.
