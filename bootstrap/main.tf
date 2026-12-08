# -----------------------------------------------------------------------------
# Remote state storage
#
# Terraform state is the most sensitive file in an IaC project: it is a full
# inventory of the estate (every resource ID, every dependency) and, for some
# resources, holds secrets in plain text. Treat it like a firewall's running
# config backup: encrypt it, version it, restrict who can read it, and log
# access to it.
#
# SC-500 tie-in: storage account security (secure transfer, shared key
# authorisation, Entra ID data-plane RBAC, soft delete, resource locks).
# -----------------------------------------------------------------------------

data "azurerm_client_config" "current" {}
data "azurerm_subscription" "current" {}

locals {
  tags = merge(
    {
      project    = "secure-agentic-platform"
      env        = var.env_key
      component  = "bootstrap"
      managed_by = "terraform"
    },
    var.tags,
  )

  # Storage account names are global DNS labels (<name>.blob.core.windows.net):
  # 3-24 chars, lowercase letters and digits only. The random suffix avoids
  # collisions with anyone else who forks this repo and keeps the name from
  # being trivially guessable.
  storage_account_name = "sttf${replace(var.env_key, "-", "")}${random_string.suffix.result}"
}

# 1. Resource group: the blast-radius boundary for everything that protects
#    state. Keeping it separate from workload resource groups means a delete
#    lock here never gets in the way of tearing down the workloads.
resource "azurerm_resource_group" "tfstate" {
  name     = "rg-tfstate-${var.env_key}"
  location = var.location
  tags     = local.tags
}

resource "random_string" "suffix" {
  length  = 4
  upper   = false
  special = false
  numeric = true

  # After a `terraform import` (state recovery), the random provider fills
  # these arguments with its defaults, which would force a new suffix and
  # therefore a NEW storage account, orphaning all state. Ignoring changes
  # makes recovery safe. See docs/bootstrap.md.
  lifecycle {
    ignore_changes = all
  }
}

# 2. Storage account for state.
resource "azurerm_storage_account" "tfstate" {
  name                     = local.storage_account_name
  resource_group_name      = azurerm_resource_group.tfstate.name
  location                 = azurerm_resource_group.tfstate.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = "LRS" # cheapest; state is small and versioned.

  # Identity is the perimeter. With shared keys off there is no "enable
  # password" for the account: no account keys, no SAS tokens signed by them.
  # Every request must carry an Entra ID token, which means MFA, Conditional
  # Access and per-identity RBAC all apply, and every access is attributable
  # to a named principal in the logs.
  shared_access_key_enabled = false

  # Portal uses Entra ID by default instead of trying keys first.
  default_to_oauth_authentication = true

  # Transport security: HTTPS only, TLS 1.2 minimum (the only value 5.x
  # accepts). The storage equivalent of disabling telnet and SSLv3.
  https_traffic_only_enabled = true
  min_tls_version            = "TLS1_2"

  # No anonymous blob access, ever. This is the setting behind most "public
  # bucket" data leaks. Default is already false in 5.x; stated explicitly so
  # the intent is reviewable.
  allow_nested_items_to_be_public = false

  # Local users are storage-specific accounts for SFTP. They bypass Entra ID,
  # like a local admin account on a switch that skips TACACS. Off.
  local_user_enabled = false
  sftp_enabled       = false

  # Copy operations may only target accounts in this same Entra tenant. Closes
  # one easy exfiltration path (server-side copy of state to an attacker's
  # account). Replication across tenants is also off (the default).
  allowed_copy_scope               = "AAD"
  cross_tenant_replication_enabled = false

  # Second layer of AES-256 encryption at the infrastructure level, with a
  # different key. No extra cost. Can only be set at creation time.
  infrastructure_encryption_enabled = true

  # DELIBERATE STAGE 1 EXCEPTION (see design doc): the public endpoint stays
  # on, protected by Entra ID only. GitHub-hosted runners come from very wide
  # IP ranges, so an IP allow list would not mean much. Stage 4 replaces this
  # with a private endpoint and a self-hosted runner inside the VNet.
  # 5.x replaced the boolean public_network_access_enabled with this enum.
  # "SecuredByPerimeter" ties the account to an Azure Network Security
  # Perimeter, a newer option worth a look in Stage 4 (FAST-CHANGING).
  public_network_access = "Enabled"

  blob_properties {
    # Every state write keeps the previous version: a rollback point if a bad
    # apply or a compromised pipeline corrupts state. Like keeping the last N
    # config archives on a router.
    versioning_enabled = true

    # Deleted blobs and containers are recoverable for 7 days.
    delete_retention_policy {
      days = 7
    }
    container_delete_retention_policy {
      days = 7
    }
  }

  tags = local.tags

  lifecycle {
    precondition {
      condition     = length(local.storage_account_name) >= 3 && length(local.storage_account_name) <= 24
      error_message = "Storage account name must be 3 to 24 characters."
    }
  }
}

# 3. Private container that holds one state blob per root/environment.
#    Created through the management plane (storage_account_id), so it works
#    with shared keys disabled.
resource "azurerm_storage_container" "tfstate" {
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.tfstate.id
  container_access_type = "private"
}

# 4. Delete lock on the resource group.
#
#    A CanNotDelete lock blocks deletes at the control plane, even for Owner,
#    until someone explicitly removes the lock. Removing it needs
#    Microsoft.Authorization/locks/delete, which Contributor does NOT have, so
#    the CI apply identity cannot remove it. It is a change-control speed bump
#    against "oops" and against an over-broad `terraform destroy`.
#
#    Note: locks protect the control plane only. They do not stop a principal
#    with Storage Blob Data Contributor from deleting or overwriting blobs;
#    versioning and soft delete cover that.
#
#    depends_on everything else in the group: the lock is created last and,
#    on `terraform destroy`, removed first. Without this, Terraform could try
#    to delete the role assignments or storage account while the lock is still
#    in place and fail halfway.
resource "azurerm_management_lock" "tfstate" {
  name       = "lock-tfstate-${var.env_key}"
  scope      = azurerm_resource_group.tfstate.id
  lock_level = "CanNotDelete"
  notes      = "Protects Terraform state and deployment identities. Remove via the bootstrap root only."

  depends_on = [
    azurerm_storage_account.tfstate,
    azurerm_storage_container.tfstate,
    azurerm_user_assigned_identity.plan,
    azurerm_user_assigned_identity.apply,
    azurerm_federated_identity_credential.plan,
    azurerm_federated_identity_credential.apply,
    azurerm_role_assignment.plan_reader,
    azurerm_role_assignment.plan_state,
    azurerm_role_assignment.apply_contributor,
    azurerm_role_assignment.apply_state,
    azurerm_role_assignment.apply_rbac_admin,
    azurerm_role_assignment.operator_state,
  ]
}

# Writes the backend settings for the other Terraform roots. Contains names
# only, no secrets and no GUIDs. Gitignored: see envs/README.md for why.
#
# No `key` here on purpose. The state account is already per tenant, so each
# root names its own blob in its backend block (for example
# key = "foundation.tfstate"). One shared key would make every root overwrite
# the same state file.
resource "local_file" "backend_hcl" {
  filename        = "${path.module}/../envs/${var.env_key}/backend.hcl"
  file_permission = "0644"
  content         = <<-EOT
    # Generated by bootstrap/ for env "${var.env_key}". Do not edit by hand.
    resource_group_name  = "${azurerm_resource_group.tfstate.name}"
    storage_account_name = "${azurerm_storage_account.tfstate.name}"
    container_name       = "${azurerm_storage_container.tfstate.name}"
    use_azuread_auth     = true
  EOT
}
