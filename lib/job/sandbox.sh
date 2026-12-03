#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# agent-bridge: a job step in a sandbox (the safe tier), with only what the OS has: bash sandbox.sh <job dir> <command...>
#
# The job's runner (lib/job/runner.sh) runs each step through this when the job was started on the safe tier
# (job_sandbox=1 in its job.env, which only this machine's own serve writes). Whatever the step is:
#   - its home is a private, empty folder in the job's folder: no SSH keys, no git, cloud or package-registry
#     credentials, no shell history; the SSH agent and the usual token variables are gone from its environment
#   - the owner's credential folders (~/.ssh, ~/.aws, ~/.config/gh, ~/.gnupg, ~/.docker, ~/.kube, agent-bridge's own
#     config, the macOS keychains) can't be read
#   - with job_net=0 (a script the peer wrote) it has no network
#   - macOS (sandbox-exec): it writes only to the job's worktree, its build folder, its own folder and temp
#   - Linux (unshare: a user and mount namespace, and a network one with job_net=0): the credential folders are empty
#     mounts; when the kernel allows no user namespace, the step doesn't run (nothing runs outside the sandbox)
jd=$1; shift
. "$jd/job.env"
rh="$(cd ~ && pwd -P)"
home="$jd/home"; mkdir -p "$home"
hide=(.ssh .aws .config/gh .gnupg .docker .kube .config/agent-bridge .netrc .npmrc .pypirc .git-credentials .config/gcloud .azure)
unset SSH_AUTH_SOCK SSH_AGENT_PID GITHUB_TOKEN GH_TOKEN GITLAB_TOKEN NPM_TOKEN NODE_AUTH_TOKEN AWS_ACCESS_KEY_ID \
  AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AZURE_CLIENT_SECRET GOOGLE_APPLICATION_CREDENTIALS ANTHROPIC_API_KEY OPENAI_API_KEY \
  HF_TOKEN CARGO_REGISTRY_TOKEN PYPI_TOKEN TWINE_PASSWORD DOCKER_AUTH_CONFIG
export HOME="$home" XDG_CONFIG_HOME="$home/.config" XDG_CACHE_HOME="$home/.cache" XDG_STATE_HOME="$home/.local/state"
# (the job's files belong to the owner; inside a user namespace git would call them someone else's)
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
q() { printf '"%s"' "$(printf '%s' "$1" | sed 's/[\\"]/\\&/g')"; }

if [ "$(uname -s)" = Darwin ]; then
  tmp="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
  deny_read=""; for h in "${hide[@]}" Library/Keychains; do deny_read+=" (subpath $(q "$rh/$h"))"; done
  writable=""; for w in "$job_wt" "$job_build" "$jd" "$tmp" /private/tmp /private/var/folders /dev; do [ -n "$w" ] && writable+=" (require-not (subpath $(q "$(cd "$w" 2>/dev/null && pwd -P || echo "$w")")))"; done
  profile="(version 1) (allow default) (deny file-read* $deny_read) (deny file-write* (require-all $writable))"
  [ "${job_net:-1}" = 1 ] || profile+=" (deny network-outbound (remote ip)) (deny network-inbound (local ip))"
  exec sandbox-exec -p "$profile" "$@"
fi

command -v unshare > /dev/null 2>&1 || { echo "agent-bridge: no sandbox here (unshare isn't installed): the step doesn't run" >&2; exit 126; }
net=(); [ "${job_net:-1}" = 1 ] || net=(--net)
mounts=""; for h in "${hide[@]}"; do [ -d "$rh/$h" ] && mounts+="mount -t tmpfs -o size=1k agent-bridge $(printf '%q' "$rh/$h") || exit 126; "; done
unshare --user --map-root-user --mount "${net[@]}" true 2> /dev/null \
  || { echo "agent-bridge: no sandbox here (this kernel allows no user namespace for unshare): the step doesn't run" >&2; exit 126; }
exec unshare --user --map-root-user --mount "${net[@]}" -- bash -c "$mounts"'exec "$@"' sandbox "$@"
