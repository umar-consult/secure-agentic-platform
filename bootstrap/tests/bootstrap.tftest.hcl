# Offline tests: no Azure credentials needed. Run with `terraform test`.
# mock_provider fakes azurerm (and local, so no file is written), so "apply"
# here only exercises Terraform's graph against fake responses. Nothing is
# created anywhere. random is real: it runs locally.

# The nil GUID is the only GUID allowed in this repo (scripts/check-no-guids.sh
# ignores it): it is obviously a placeholder and identifies nothing.
mock_provider "local" {}

mock_provider "azurerm" {
  mock_data "azurerm_subscription" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000"
    }
  }
  mock_data "azurerm_client_config" {
    defaults = {
      object_id = "00000000-0000-0000-0000-000000000000"
    }
  }
  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-mock"
    }
  }
  mock_resource "azurerm_storage_account" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-mock/providers/Microsoft.Storage/storageAccounts/stmock"
    }
  }
  mock_resource "azurerm_storage_container" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-mock/providers/Microsoft.Storage/storageAccounts/stmock/blobServices/default/containers/tfstate"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-mock/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-mock"
      principal_id = "00000000-0000-0000-0000-000000000000"
      client_id    = "00000000-0000-0000-0000-000000000000"
    }
  }
}

variables {
  env_key      = "markor-platform"
  location     = "canadacentral"
  github_owner = "example-owner"
  github_repo  = "example-repo"
}

run "state_account_is_locked_down" {
  command = apply

  assert {
    condition     = can(regex("^sttfmarkorplatform[a-z0-9]{4}$", azurerm_storage_account.tfstate.name))
    error_message = "Storage account name does not follow sttf<envkey><4 chars>."
  }
  assert {
    condition     = azurerm_storage_account.tfstate.shared_access_key_enabled == false
    error_message = "Shared key access must be disabled."
  }
  assert {
    condition     = azurerm_storage_account.tfstate.allow_nested_items_to_be_public == false
    error_message = "Anonymous blob access must be disabled."
  }
  assert {
    condition     = azurerm_storage_account.tfstate.blob_properties[0].versioning_enabled
    error_message = "Blob versioning must be on."
  }
  assert {
    condition     = azurerm_management_lock.tfstate.lock_level == "CanNotDelete"
    error_message = "Resource group must carry a CanNotDelete lock."
  }
}

run "federated_subjects_are_exact" {
  command = apply

  assert {
    condition     = azurerm_federated_identity_credential.plan.subject == "repo:example-owner/example-repo:pull_request"
    error_message = "Plan identity subject is wrong."
  }
  assert {
    condition     = azurerm_federated_identity_credential.apply.subject == "repo:example-owner/example-repo:environment:markor-platform"
    error_message = "Apply identity subject is wrong."
  }
}

run "pipeline_identities_never_get_owner" {
  command = apply

  assert {
    condition = alltrue([
      for r in [
        azurerm_role_assignment.plan_reader,
        azurerm_role_assignment.plan_state,
        azurerm_role_assignment.apply_contributor,
        azurerm_role_assignment.apply_state,
      ] : !contains(["Owner", "User Access Administrator"], r.role_definition_name)
    ])
    error_message = "A pipeline identity was granted Owner or User Access Administrator."
  }
}

run "rejects_bad_env_key" {
  command = plan

  variables {
    env_key = "Markor_Platform"
  }

  expect_failures = [var.env_key]
}
