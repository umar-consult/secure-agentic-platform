# -----------------------------------------------------------------------------
# Deployment identities for GitHub Actions (no secrets anywhere)
#
# Two user-assigned managed identities, trusted through OIDC workload identity
# federation. GitHub's token service signs a short-lived JWT that says "this
# job runs in repo X, for event/environment Y". Entra ID checks the issuer,
# audience and subject against the federated credential and swaps it for an
# Azure token valid for about an hour. No client secret or certificate exists
# to leak, rotate or forget.
#
# Network analogy: this is 802.1X with certificate-based EAP instead of a
# shared pre-shared key. The supplicant proves who it is on every connection,
# and the RADIUS policy (the federated credential subject) decides which VLAN
# (role) it lands in.
#
# Split plan/apply = separation of duties. Anything that runs on a pull
# request (code nobody has reviewed yet) only gets read access. Write access
# needs the GitHub environment, which is where you put required reviewers.
#
# SC-500 tie-in: managed identities, workload identity federation, Azure RBAC
# scoping and least privilege.
# -----------------------------------------------------------------------------

locals {
  github_oidc_issuer   = "https://token.actions.githubusercontent.com"
  github_oidc_audience = "api://AzureADTokenExchange"

  # The "repo:..." part of the subject. Immutable form (owner@id/repo@id) for
  # repositories that use it, which is every repository created on github.com
  # after 15 July 2026, including this one. See variables.tf.
  github_repo_path = (
    var.github_repo_id == null
    ? "${var.github_owner}/${var.github_repo}"
    : "${var.github_owner}@${var.github_owner_id}/${var.github_repo}@${var.github_repo_id}"
  )
}

# 5. Identities. They live in the locked state resource group so a workload
#    `terraform destroy` can never delete the identity it is running as.
resource "azurerm_user_assigned_identity" "plan" {
  name                = "id-tf-plan-${var.env_key}"
  resource_group_name = azurerm_resource_group.tfstate.name
  location            = azurerm_resource_group.tfstate.location
  tags                = local.tags
}

resource "azurerm_user_assigned_identity" "apply" {
  name                = "id-tf-apply-${var.env_key}"
  resource_group_name = azurerm_resource_group.tfstate.name
  location            = azurerm_resource_group.tfstate.location
  tags                = local.tags
}

# 6. Federated credentials: the trust rule that says WHICH GitHub workflow may
#    become WHICH identity. The subject is matched exactly (no wildcards).
#
#    The subject uses GitHub's immutable form (names plus numeric IDs), which
#    defends against an attacker re-creating a deleted repo or account under
#    the same name. A mismatch fails sign-in with AADSTS700213 / AADSTS70021
#    ("no matching federated identity record"); the plan and apply workflows
#    print the subject GitHub actually sent, so compare the two.
#
#    FAST-CHANGING: GitHub's subject format changed in 2026 and can be
#    customised per repo or org. Azure also has "flexible federated identity
#    credentials" with pattern matching. Check current GitHub and Microsoft
#    docs before relying on either.

# Plan identity: any workflow triggered by a pull_request event in this repo.
# GitHub does not issue OIDC tokens to pull requests from forks by default, so
# this covers branches pushed by people with write access to the repo.
resource "azurerm_federated_identity_credential" "plan" {
  name                      = "github-pull-request"
  user_assigned_identity_id = azurerm_user_assigned_identity.plan.id
  issuer                    = local.github_oidc_issuer
  audience                  = [local.github_oidc_audience]
  subject                   = "repo:${local.github_repo_path}:pull_request"
}

# Apply identity: only jobs that declare `environment: <env_key>`. This is only
# as strong as the GitHub environment's protection rules. Configure that
# environment with required reviewers and "deployment branches: main only",
# otherwise any branch could claim the environment and get Contributor.
resource "azurerm_federated_identity_credential" "apply" {
  name                      = "github-environment-${var.env_key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.apply.id
  issuer                    = local.github_oidc_issuer
  audience                  = [local.github_oidc_audience]
  subject                   = "repo:${local.github_repo_path}:environment:${var.env_key}"
}

# 7. Role assignments.
#
#    Control plane (ARM) and data plane (blob contents) are separate
#    permission systems in Azure, like management-plane vs data-plane ACLs on
#    a firewall. Contributor on the subscription does NOT let you read blob
#    data once shared keys are off, so each identity also gets a data-plane
#    role, scoped to the one container rather than the whole account.

# Plan: read everything in the subscription to compute a diff, change nothing.
resource "azurerm_role_assignment" "plan_reader" {
  scope                            = data.azurerm_subscription.current.id
  role_definition_name             = "Reader"
  principal_id                     = azurerm_user_assigned_identity.plan.principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true # new identity; avoids replication-lag failures
}

# Plan still needs write on the state blob: `terraform plan` takes a blob lease
# to lock state, and refreshes state. See the PR notes on why this is a known
# weakness to revisit in Stage 4.
resource "azurerm_role_assignment" "plan_state" {
  scope                            = azurerm_storage_container.tfstate.id
  role_definition_name             = "Storage Blob Data Contributor"
  principal_id                     = azurerm_user_assigned_identity.plan.principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

# Apply: create, change and delete resources. Contributor cannot grant access
# (no role assignment writes) and cannot remove locks.
#
# KNOWN GAP: Contributor at subscription scope also covers this resource group,
# so the apply identity could, for example, re-enable shared keys on the state
# account or add a federated credential to its own identity. Stage 4 closes
# this (deny assignment via a deployment stack, Azure Policy, or moving the
# state and identities to a separate management subscription).
resource "azurerm_role_assignment" "apply_contributor" {
  scope                            = data.azurerm_subscription.current.id
  role_definition_name             = "Contributor"
  principal_id                     = azurerm_user_assigned_identity.apply.principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

resource "azurerm_role_assignment" "apply_state" {
  scope                            = azurerm_storage_container.tfstate.id
  role_definition_name             = "Storage Blob Data Contributor"
  principal_id                     = azurerm_user_assigned_identity.apply.principal_id
  principal_type                   = "ServicePrincipal"
  skip_service_principal_aad_check = true
}

# The apply identity's right to create role assignments, with a condition that
# limits which roles and which principals, is in rbac-delegation.tf.

# The human operator running this bootstrap (whoever is signed in to `az`).
# Needed so local `terraform init` against the new backend works with Entra
# auth. Scoped to the container, not the account or subscription.
resource "azurerm_role_assignment" "operator_state" {
  scope                = azurerm_storage_container.tfstate.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}
