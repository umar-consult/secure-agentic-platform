#!/usr/bin/env bash
# Loads one environment's settings from TF_ENVIRONMENTS into the job,
# masking every identifier FIRST so no later step can print it.
#
# Usage: load-env.sh <env> <plan|apply>
#
# Why mask identifiers that are not secrets? This repo is public, and so are
# its Actions logs. Tenant and subscription IDs are reconnaissance (they show
# up in every Azure resource ID that Terraform or an error message prints).
# `::add-mask::` tells the runner to replace the value with *** in every log
# line from now on, like a syslog filter that strips internal IPs before logs
# leave the building.
set -euo pipefail

env_name="$1"
identity="$2"
case "$identity" in plan | apply) ;; *)
  echo "::error::identity must be plan or apply"
  exit 1
  ;;
esac

entry="$(jq -ce --arg e "$env_name" '.[] | select(.env == $e)' <<<"${TF_ENVIRONMENTS:?TF_ENVIRONMENTS is not set}")" || {
  echo "::error::No entry for '$env_name' in TF_ENVIRONMENTS."
  exit 1
}
get() { jq -r --arg k "$1" '.[$k]' <<<"$entry"; }

for k in tenant_id subscription_id plan_client_id apply_client_id state_storage_account; do
  echo "::add-mask::$(get "$k")"
done

client_id="$(get "${identity}_client_id")"

{
  # Terraform's azurerm provider and backend sign in with the job's GitHub
  # OIDC token themselves (they read ACTIONS_ID_TOKEN_REQUEST_URL/TOKEN), and
  # fetch a fresh one when needed. No az CLI session, no client secret.
  echo "ARM_USE_OIDC=true"
  echo "ARM_TENANT_ID=$(get tenant_id)"
  echo "ARM_SUBSCRIPTION_ID=$(get subscription_id)"
  echo "ARM_CLIENT_ID=$client_id"
  echo "STATE_RESOURCE_GROUP=$(get state_resource_group)"
  echo "STATE_STORAGE_ACCOUNT=$(get state_storage_account)"
  echo "STATE_CONTAINER=$(get state_container)"
  echo "TF_VAR_env_key=$env_name"
  echo "TF_IN_AUTOMATION=1"
  echo "TF_INPUT=0"
} >> "${GITHUB_ENV:?}"

echo "Loaded settings for '$env_name' with the $identity identity (identifiers masked)."
