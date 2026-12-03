#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# tools/release.sh: tag the current commit as a release, signed with the release key (git's own SSH signing).
#
#   tools/release.sh            checks that the three version strings agree and the tree is clean, then makes the
#                               signed tag v<version> on HEAD (push it with the branch: git push --follow-tags)
#
# agent-bridge update installs only a commit that a tag signed by a key in .claude-plugin/release-signers points at,
# and it reads that file from the copy already installed, so a release can't vouch for itself. The release key is
# ~/.ssh/agent_bridge_release_ed25519 on the machine releases are made on (AGENT_BRIDGE_RELEASE_KEY elsewhere): made
# once, never committed; its public half is the line in release-signers.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"; cd "$root"
key="${AGENT_BRIDGE_RELEASE_KEY:-$HOME/.ssh/agent_bridge_release_ed25519}"
die() { echo "release: $*" >&2; exit 2; }
[ -f "$key" ] && [ -f "$key.pub" ] || die "no release key at $key"
grep -qF "$(cut -d' ' -f2 "$key.pub")" .claude-plugin/release-signers || die "$key.pub isn't in .claude-plugin/release-signers"
v="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([0-9.]*\)".*/\1/p' .claude-plugin/plugin.json | head -1)"
[ -n "$v" ] || die "no version in .claude-plugin/plugin.json"
grep -qx "AB_VERSION=$v" bin/agent-bridge || die "AB_VERSION in bin/agent-bridge isn't $v"
grep -qF "\$AbVersion = '$v'" bin/agent-bridge.ps1 || die "\$AbVersion in bin/agent-bridge.ps1 isn't $v"
[ -z "$(git status --porcelain --untracked-files=no)" ] || die "the tree has changes: commit them first"
! git rev-parse -q --verify "refs/tags/v$v" >/dev/null || die "v$v is tagged already"
git -c gpg.format=ssh -c "user.signingkey=$key.pub" tag -s -m "agent-bridge $v" "v$v"
git -c gpg.ssh.allowedSignersFile=.claude-plugin/release-signers verify-tag "v$v" 2>/dev/null || die "the new tag doesn't verify against release-signers"
echo "Tagged v$v (signed). Push it with the branch: git push --follow-tags"
