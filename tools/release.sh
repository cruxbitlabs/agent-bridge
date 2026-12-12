#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
# tools/release.sh: tag the current commit as a release, signed with the release key (git's own SSH signing), and make
# what the release ships.
#
#   tools/release.sh            checks that the three version strings agree, the tree is clean and the release before
#                               this one knows the key, makes the signed tag
#                               v<version> on HEAD, then the files below
#   tools/release.sh --package  only the files below, for the tag v<version> made before (it must verify)
#
# Into dist/v<version>/ (ignored by git), all made from the signed tag, never from the working tree:
#   agent-bridge-<v>.tar.gz, agent-bridge-<v>.zip   the release (git archive), the assets Homebrew and Scoop fetch
#   install.sh, install.ps1                          the installers as tagged
#   SHA256SUMS, SHA256SUMS.sig                       their checksums, signed with the release key (ssh-keygen -Y sign,
#                                                    namespace "file"): ssh-keygen -Y verify checks them
#   agent-bridge.rb                                  the Homebrew formula (cruxbitlabs/homebrew-tap, Formula/)
#   agent-bridge.json                                the Scoop manifest (cruxbitlabs/scoop-bucket, bucket/)
# With AGENT_BRIDGE_TAP and AGENT_BRIDGE_BUCKET naming clones of those two repositories, the formula and the manifest
# are copied in and committed there, signed with the release key. Nothing is pushed: it prints what to push and upload.
#
# agent-bridge update installs only a commit that a tag signed by a key in .claude-plugin/release-signers points at,
# and it reads that file from the copy already installed, so a release can't vouch for itself. The release key is
# ~/.ssh/agent_bridge_release_ed25519 on the machine releases are made on (AGENT_BRIDGE_RELEASE_KEY elsewhere): made
# once, never committed; its public half is the line in release-signers. Homebrew and Scoop check the checksum their
# formula pins; install.sh and install.ps1 check the tag's signature themselves.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"; cd "$root"
key="${AGENT_BRIDGE_RELEASE_KEY:-$HOME/.ssh/agent_bridge_release_ed25519}"
die() { echo "release: $*" >&2; exit 2; }
package_only=""; case "${1:-}" in --package) package_only=1 ;; "") ;; *) die "tools/release.sh [--package]" ;; esac
[ -f "$key" ] && [ -f "$key.pub" ] || die "no release key at $key"
grep -qF "$(cut -d' ' -f2 "$key.pub")" .claude-plugin/release-signers || die "$key.pub isn't in .claude-plugin/release-signers"
v="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([0-9.]*\)".*/\1/p' .claude-plugin/plugin.json | head -1)"
[ -n "$v" ] || die "no version in .claude-plugin/plugin.json"
verify() { git -c gpg.ssh.allowedSignersFile=.claude-plugin/release-signers verify-tag "v$v" 2>/dev/null; }
if [ -z "$package_only" ]; then
  grep -qx "AB_VERSION=$v" bin/agent-bridge || die "AB_VERSION in bin/agent-bridge isn't $v"
  grep -qF "\$AbVersion = '$v'" bin/agent-bridge.ps1 || die "\$AbVersion in bin/agent-bridge.ps1 isn't $v"
  [ -z "$(git status --porcelain --untracked-files=no)" ] || die "the tree has changes: commit them first"
  ! git rev-parse -q --verify "refs/tags/v$v" >/dev/null || die "v$v is tagged already (tools/release.sh --package makes its files)"
  # Installed copies trust the keys their own release listed: a key they don't know yet would leave them all behind. So a
  # new key is listed in one release, signed with a key that was known before, and signs from the next one on
  git fetch -q --tags origin 2>/dev/null || true
  prev="$(git tag -l 'v[0-9]*' | sed 's/^v//' | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -1)"
  if [ -n "$prev" ] && ! git show "v$prev:.claude-plugin/release-signers" 2>/dev/null | grep -qF "$(cut -d' ' -f2 "$key.pub")"; then
    die "installed copies don't know this machine's release key yet: v$prev doesn't list it, so they would all refuse v$v. Sign v$v on a machine whose key v$prev lists; from the release after it, this key works"
  fi
  git -c gpg.format=ssh -c "user.signingkey=$key.pub" tag -s -m "agent-bridge $v" "v$v"
  verify || die "the new tag doesn't verify against release-signers"
  echo "Tagged v$v (signed)."
else
  verify || die "v$v isn't tagged, or its tag doesn't verify against release-signers"
fi

# --- What the release ships, from the tag ---
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
d="$root/dist/v$v"; rm -rf "$d"; mkdir -p "$d"
git archive --format=tar.gz --prefix="agent-bridge-$v/" -o "$d/agent-bridge-$v.tar.gz" "v$v"
git archive --format=zip --prefix="agent-bridge-$v/" -o "$d/agent-bridge-$v.zip" "v$v"
git show "v$v:install/install.sh" > "$d/install.sh"; git show "v$v:install/install.ps1" > "$d/install.ps1"
(cd "$d" && for f in "agent-bridge-$v.tar.gz" "agent-bridge-$v.zip" install.sh install.ps1; do echo "$(sha "$f")  $f"; done > SHA256SUMS)
ssh-keygen -q -Y sign -f "$key" -n file "$d/SHA256SUMS" && [ -f "$d/SHA256SUMS.sig" ] || die "couldn't sign SHA256SUMS"
tgz_sha="$(sha "$d/agent-bridge-$v.tar.gz")"; zip_sha="$(sha "$d/agent-bridge-$v.zip")"
url="https://github.com/cruxbitlabs/agent-bridge/releases/download/v$v"
desc="Link coding agents across your machines over SSH: builds, code, messages"

# The Homebrew formula: the release in libexec, agent-bridge on PATH through brew's own exec script
cat > "$d/agent-bridge.rb" <<EOF
# SPDX-License-Identifier: AGPL-3.0-or-later
# Written by agent-bridge's tools/release.sh for v$v: edit that script, not this file.
class AgentBridge < Formula
  desc "$desc"
  homepage "https://github.com/cruxbitlabs/agent-bridge"
  url "$url/agent-bridge-$v.tar.gz"
  sha256 "$tgz_sha"
  license "AGPL-3.0-or-later"

  depends_on "jq"

  def install
    libexec.install Dir["*"], ".claude-plugin"
    bin.write_exec_script libexec/"bin/agent-bridge"
  end

  def caveats
    <<~EOS
      Run \`agent-bridge setup\` to wire agent-bridge into the agent CLIs on this machine
      (Claude Code, Codex, Gemini CLI, Grok Build, Antigravity): it asks once for each.
      Then \`agent-bridge pair\` links this machine with another (docs: https://cruxbitlabs.github.io/agent-bridge/).
    EOS
  end

  test do
    assert_match "agent-bridge #{version}", shell_output("#{bin}/agent-bridge version")
  end
end
EOF

# The Scoop manifest: the release in Scoop's app folder, bin\agent-bridge.cmd as the command (it needs PowerShell 7.4)
jq -n --arg v "$v" --arg d "$desc" --arg u "$url/agent-bridge-$v.zip" --arg h "$zip_sha" '{
  version: $v, description: $d, homepage: "https://github.com/cruxbitlabs/agent-bridge", license: "AGPL-3.0-or-later",
  notes: ["agent-bridge needs PowerShell 7.4 or later (winget install Microsoft.PowerShell) and git.",
          "Run agent-bridge setup to wire it into the agent CLIs on this machine; it asks once for each."],
  suggest: {git: "git", "PowerShell 7": "pwsh"},
  url: $u, hash: $h, extract_dir: "agent-bridge-\($v)", bin: "bin\\agent-bridge.cmd",
  checkver: "github",
  autoupdate: {url: "https://github.com/cruxbitlabs/agent-bridge/releases/download/v$version/agent-bridge-$version.zip",
               extract_dir: "agent-bridge-$version"}}' > "$d/agent-bridge.json"

# Into the tap and the bucket, committed (signed) when their clones are named; pushed by the owner
for x in "${AGENT_BRIDGE_TAP:-}|Formula/agent-bridge.rb|agent-bridge.rb" "${AGENT_BRIDGE_BUCKET:-}|bucket/agent-bridge.json|agent-bridge.json"; do
  repo="${x%%|*}"; rest="${x#*|}"; dest="${rest%%|*}"; src="${rest#*|}"
  [ -n "$repo" ] || continue
  [ -d "$repo/.git" ] || die "$repo isn't a git clone"
  mkdir -p "$repo/$(dirname "$dest")"; cp "$d/$src" "$repo/$dest"
  git -C "$repo" add "$dest"
  git -C "$repo" -c gpg.format=ssh -c "user.signingkey=$key.pub" commit -S -q -m "agent-bridge $v" -- "$dest" && echo "committed $dest in $repo"
done

echo "Made dist/v$v: $(cd "$d" && ls | tr '\n' ' ')"
echo "To publish (the owner's call):"
echo "  git push --follow-tags"
echo "  gh release create v$v --verify-tag --title 'agent-bridge $v' dist/v$v/agent-bridge-$v.tar.gz dist/v$v/agent-bridge-$v.zip dist/v$v/install.sh dist/v$v/install.ps1 dist/v$v/SHA256SUMS dist/v$v/SHA256SUMS.sig"
echo "  then push the tap and the bucket (or copy dist/v$v/agent-bridge.rb and .json there first: AGENT_BRIDGE_TAP, AGENT_BRIDGE_BUCKET)"
