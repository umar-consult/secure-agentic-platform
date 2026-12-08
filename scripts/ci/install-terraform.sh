#!/usr/bin/env bash
# Installs a pinned Terraform CLI on a GitHub-hosted runner and checks it
# against a pinned SHA-256 before it ever runs.
#
# Why not an action (hashicorp/setup-terraform)? Every third-party action is
# code that runs inside the job that holds the Azure OIDC token. Fewer
# dependencies = smaller supply chain. The hash below was taken from
# HashiCorp's SHA256SUMS file after checking that file's GPG signature against
# HashiCorp's published key (fingerprint C874 011F 0AB4 0511 0D02 1055 3436
# 5D94 72D7 468F). Pinning the hash here means a tampered download fails even
# if releases.hashicorp.com were compromised later.
#
# To upgrade: download terraform_<v>_SHA256SUMS and .sig from
# https://releases.hashicorp.com/terraform/<v>/, verify with
# `gpg --verify`, copy the linux_amd64 line's hash here, and change VERSION.
set -euo pipefail

VERSION="1.17.3"
SHA256="c020da3e2b9e6ab1484119034bfe4233aa2b1669fc10e2455edded020ccd0510"

dir="${RUNNER_TEMP:-/tmp}/terraform-${VERSION}"
mkdir -p "$dir"
zip="$dir/terraform.zip"
curl -fsSL --retry 3 -o "$zip" \
  "https://releases.hashicorp.com/terraform/${VERSION}/terraform_${VERSION}_linux_amd64.zip"
echo "${SHA256}  ${zip}" | sha256sum -c --quiet -
unzip -oq "$zip" -d "$dir"
rm -f "$zip"

if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$dir" >> "$GITHUB_PATH"
fi
"$dir/terraform" version
