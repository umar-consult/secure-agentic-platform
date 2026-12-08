#!/usr/bin/env bash
# Refuses to deploy to a GitHub environment that is not protected.
#
# The apply identity's federated credential trusts ANY job that says
# `environment: <name>`. The GitHub environment's protection rules (required
# reviewer, main only) are therefore the real control. Two ways that control
# can silently vanish:
#   - The environment does not exist. GitHub then CREATES it, unprotected,
#     the first time a job names it, and the job runs straight away.
#   - Someone edits the rules away.
# This check runs in a job before the gated one, so it sees the environment
# as it is before anything can auto-create it. It is a guard against
# misconfiguration, not against an admin: verify the control plane before
# trusting it (zero trust: assume nothing is configured until you have
# checked).
#
# Usage: check-environment-protection.sh <env>...
# Needs GITHUB_TOKEN with `actions: read`, GITHUB_REPOSITORY, GITHUB_API_URL.
# FAST-CHANGING: GitHub's environments REST API fields.
set -euo pipefail

api() {
  curl -fsS -H "Authorization: Bearer ${GITHUB_TOKEN:?}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "${GITHUB_API_URL:-https://api.github.com}/repos/${GITHUB_REPOSITORY:?}/$1"
}

failed=0
for env_name in "$@"; do
  bad=0
  if ! [[ "$env_name" =~ ^[a-z][a-z0-9]*(-[a-z0-9]+)*$ ]]; then
    echo "::error::Invalid environment name."
    exit 1
  fi
  if ! env_json="$(api "environments/${env_name}" 2>/dev/null)"; then
    echo "::error::GitHub environment '$env_name' does not exist. Create it with a required reviewer and main as the only deployment branch BEFORE running apply (see docs/pipelines.md)."
    failed=1
    continue
  fi

  reviewers="$(jq '[.protection_rules[]? | select(.type == "required_reviewers") | .reviewers[]?] | length' <<<"$env_json")"
  if [ "$reviewers" -lt 1 ]; then
    echo "::error::Environment '$env_name' has no required reviewer."
    bad=1
  fi

  if [ "$(jq -r '.deployment_branch_policy.custom_branch_policies // false' <<<"$env_json")" != "true" ]; then
    echo "::error::Environment '$env_name' must use 'Selected branches and tags' with only main."
    bad=1
  else
    branches="$(api "environments/${env_name}/deployment-branch-policies" |
      jq -c '[.branch_policies[] | "\(.type // "branch"):\(.name)"] | sort')"
    if [ "$branches" != '["branch:main"]' ]; then
      echo "::error::Environment '$env_name' deployment branches must be exactly 'main' (found $branches)."
      bad=1
    fi
  fi

  if [ "$(jq -r '.can_admins_bypass // false' <<<"$env_json")" = "true" ]; then
    echo "::warning::Environment '$env_name' lets administrators bypass its protection rules. Untick 'Allow administrators to bypass configured protection rules' (see docs/pipelines.md)."
  fi

  if [ "$bad" -eq 0 ]; then
    echo "Environment '$env_name': required reviewer and main-only branch policy in place."
  else
    failed=1
  fi
done
exit "$failed"
