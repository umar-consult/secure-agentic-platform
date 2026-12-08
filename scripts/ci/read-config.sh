#!/usr/bin/env bash
# First job of both pipelines. Decides WHAT runs, before anything signs in.
#
# Inputs (environment variables set by the workflow):
#   TF_ENVIRONMENTS  the repository variable: a JSON array, one object per
#                    environment (see docs/pipelines.md). May be empty.
#   IS_FORK          "true" when a pull request comes from a fork.
#
# Writes to $GITHUB_OUTPUT:
#   roots        space-separated roots that exist, in apply order
#   envs         JSON array of environment names, for the job matrix
#   can_sign_in  "true" when Azure jobs should run at all
#
# It never prints tenant, subscription or client IDs. Run from the repo root.
set -euo pipefail

out="${GITHUB_OUTPUT:-/dev/stdout}"
guid='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

# 1. Roots: listed AND present.
roots=()
while IFS= read -r line || [ -n "$line" ]; do
  r="${line%%#*}"
  r="$(echo "$r" | tr -d '[:space:]')"
  [ -z "$r" ] && continue
  if ! [[ "$r" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
    echo "::error::Invalid root name '$r' in .github/terraform-roots.txt"
    exit 1
  fi
  if [ -d "$r" ]; then
    roots+=("$r")
  else
    echo "::notice::Root '$r' is listed but does not exist yet; skipped."
  fi
done < .github/terraform-roots.txt

# 2. Environments: validate the shape of the variable without echoing it.
envs='[]'
if [ -n "${TF_ENVIRONMENTS:-}" ]; then
  if ! jq -e 'type == "array" and length > 0' >/dev/null 2>&1 <<<"$TF_ENVIRONMENTS"; then
    echo "::error::TF_ENVIRONMENTS must be a non-empty JSON array. See docs/pipelines.md."
    exit 1
  fi
  fields='["env","tenant_id","subscription_id","plan_client_id","apply_client_id","state_resource_group","state_storage_account","state_container"]'
  bad="$(jq -r --argjson f "$fields" '
    to_entries[] | .key as $i | .value as $e
    | ($f - ($e | keys))[] | "entry \($i): missing \(.)"' <<<"$TF_ENVIRONMENTS" | paste -sd ';' -)"
  if [ -n "$bad" ]; then
    echo "::error::TF_ENVIRONMENTS is incomplete: $bad"
    exit 1
  fi
  while IFS= read -r e; do
    if ! [[ "$e" =~ ^[a-z][a-z0-9]*(-[a-z0-9]+)*$ ]]; then
      echo "::error::TF_ENVIRONMENTS has an invalid env name. Use the bootstrap env_key (lowercase, digits, hyphens)."
      exit 1
    fi
  done < <(jq -r '.[].env' <<<"$TF_ENVIRONMENTS")
  for k in tenant_id subscription_id plan_client_id apply_client_id; do
    while IFS= read -r v; do
      if ! [[ "$v" =~ $guid ]]; then
        echo "::error::TF_ENVIRONMENTS field '$k' is not a GUID in one of the entries."
        exit 1
      fi
    done < <(jq -r --arg k "$k" '.[][$k]' <<<"$TF_ENVIRONMENTS")
  done
  if [ "$(jq '[.[].env] | length != (unique | length)' <<<"$TF_ENVIRONMENTS")" = "true" ]; then
    echo "::error::TF_ENVIRONMENTS lists the same env twice."
    exit 1
  fi
  envs="$(jq -c '[.[].env]' <<<"$TF_ENVIRONMENTS")"
fi

# 3. Decide.
can_sign_in=false
if [ "${IS_FORK:-false}" = "true" ]; then
  # GitHub does not give fork pull requests an OIDC token (nor variables we
  # would trust). Their plans run after a maintainer re-pushes the branch.
  echo "::notice::Pull request from a fork: Azure plan skipped. Static checks still run."
elif [ "$envs" = "[]" ]; then
  if [ "${#roots[@]}" -gt 0 ]; then
    echo "::error::Roots exist (${roots[*]}) but the TF_ENVIRONMENTS repository variable is not set. See docs/pipelines.md."
    exit 1
  fi
  echo "::notice::TF_ENVIRONMENTS is not set and no roots exist yet: nothing to sign in for."
else
  can_sign_in=true
fi

{
  echo "roots=${roots[*]:-}"
  echo "envs=$envs"
  echo "can_sign_in=$can_sign_in"
} >> "$out"

echo "Roots to run: ${roots[*]:-(none yet)}"
echo "Environments: $(jq -r 'join(", ")' <<<"$envs")"
