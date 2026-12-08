#!/usr/bin/env bash
# Runs `terraform plan` (and, in apply mode, `terraform apply` of that exact
# plan) for each root, in order.
#
# Usage: tf-run.sh <plan|apply> <root>...
# Needs the variables load-env.sh sets. Run from the repo root.
#
# What reaches the PUBLIC log: only resource addresses and actions
# (for example `azurerm_key_vault.main  create`), written to the job summary.
# The full plan is never printed and the plan file is never uploaded as an
# artifact. A Terraform plan contains attribute values: names, IP ranges,
# email addresses and sometimes secrets. On a public repo, Actions logs and
# artifacts are readable by anyone. Review the full plan locally (see
# docs/pipelines.md). Errors are printed, with identifiers masked.
set -euo pipefail

mode="$1"
shift
case "$mode" in plan | apply) ;; *)
  echo "::error::mode must be plan or apply"
  exit 1
  ;;
esac

repo_root="$(pwd)"
summary="${GITHUB_STEP_SUMMARY:-/dev/stdout}"

if [ "$#" -eq 0 ]; then
  echo "No Terraform roots exist yet (see .github/terraform-roots.txt). Sign-in was checked; nothing to $mode."
  echo "### ${TF_VAR_env_key:-env}: no Terraform roots yet, nothing to $mode" >>"$summary"
  exit 0
fi

for root in "$@"; do
  echo "::group::$root: init"
  cd "$repo_root/$root"
  # Each root sets its own `key` in its backend block; the rest comes from
  # TF_ENVIRONMENTS, never from a committed file (see envs/README.md).
  if ! terraform init -no-color \
    -backend-config="resource_group_name=${STATE_RESOURCE_GROUP}" \
    -backend-config="storage_account_name=${STATE_STORAGE_ACCOUNT}" \
    -backend-config="container_name=${STATE_CONTAINER}" \
    -backend-config="use_azuread_auth=true" >init.log 2>&1; then
    cat init.log
    echo "::endgroup::"
    echo "::error::$root: terraform init failed"
    exit 1
  fi
  echo "::endgroup::"

  echo "$root: planning (full plan not printed, see the job summary for the list of changes)"
  set +e
  terraform plan -no-color -lock-timeout=10m -detailed-exitcode -out=tfplan >plan.log 2>&1
  rc=$?
  set -e

  case "$rc" in
  0)
    echo "$root: no changes."
    echo "### ${TF_VAR_env_key}: \`$root\` has no changes" >>"$summary"
    ;;
  2)
    {
      echo "### ${TF_VAR_env_key}: \`$root\` changes"
      echo
      echo "| Resource | Action |"
      echo "|---|---|"
      terraform show -json tfplan | jq -r '
        .resource_changes[]?
        | select(.change.actions != ["no-op"] and .change.actions != ["read"])
        | "| `\(.address)` | \(.change.actions | join(" then ")) |"'
      echo
      terraform show -json tfplan | jq -r '
        [.resource_changes[]? | .change.actions] as $a
        | "Plan: \([$a[] | select(index("create"))] | length) to add, \([$a[] | select(. == ["update"])] | length) to change, \([$a[] | select(index("delete"))] | length) to destroy."'
    } >>"$summary"
    grep -E '^Plan: ' plan.log || true

    if [ "$mode" = "apply" ]; then
      echo "$root: applying the plan above"
      if ! terraform apply -no-color -lock-timeout=10m tfplan >apply.log 2>&1; then
        cat apply.log
        rm -f tfplan
        echo "::error::$root: terraform apply failed. State is versioned; see docs/pipelines.md before re-running."
        exit 1
      fi
      grep -E '^Apply complete' apply.log | tee -a "$summary"
    fi
    ;;
  *)
    cat plan.log
    rm -f tfplan
    echo "::error::$root: terraform plan failed"
    exit 1
    ;;
  esac
  rm -f tfplan plan.log apply.log init.log
done
