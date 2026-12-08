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
  location     = "eastus2"
  github_owner = "example-owner"
  github_repo  = "example-repo"

  github_owner_id = "111"
  github_repo_id  = "222"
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
    condition     = azurerm_federated_identity_credential.plan.subject == "repo:example-owner@111/example-repo@222:pull_request"
    error_message = "Plan identity subject is wrong."
  }
  assert {
    condition     = azurerm_federated_identity_credential.apply.subject == "repo:example-owner@111/example-repo@222:environment:markor-platform"
    error_message = "Apply identity subject is wrong."
  }
}

# Older repositories that still send name-only subjects.
run "name_only_subjects_when_ids_unset" {
  command = apply
  variables {
    github_owner_id = null
    github_repo_id  = null
  }
  assert {
    condition     = azurerm_federated_identity_credential.plan.subject == "repo:example-owner/example-repo:pull_request"
    error_message = "Name-only plan subject is wrong."
  }
}

run "rejects_half_set_github_ids" {
  command = plan
  variables {
    github_repo_id = null
  }
  expect_failures = [var.github_repo_id]
}

run "github_environment_json_has_every_field" {
  command = apply
  assert {
    condition = alltrue([
      for k in ["env", "tenant_id", "subscription_id", "plan_client_id", "apply_client_id", "state_resource_group", "state_storage_account", "state_container"] :
      contains(keys(jsondecode(output.github_environment_json)), k)
    ])
    error_message = "github_environment_json is missing a field the workflows read."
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
        azurerm_role_assignment.apply_rbac_admin,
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

# The apply identity's RBAC Administrator assignment must carry the condition,
# and the condition must cover writes AND deletes, pin the principal type and
# exclude both pipeline identities.
run "apply_rbac_admin_is_conditioned" {
  command = apply

  assert {
    condition     = azurerm_role_assignment.apply_rbac_admin.role_definition_name == "Role Based Access Control Administrator"
    error_message = "Apply identity should get Role Based Access Control Administrator, nothing broader."
  }
  assert {
    condition     = azurerm_role_assignment.apply_rbac_admin.condition_version == "2.0" && length(azurerm_role_assignment.apply_rbac_admin.condition) > 0
    error_message = "RBAC Administrator without a condition is equivalent to User Access Administrator."
  }
  assert {
    condition = alltrue([
      strcontains(azurerm_role_assignment.apply_rbac_admin.condition, "ActionMatches{'Microsoft.Authorization/roleAssignments/write'}"),
      strcontains(azurerm_role_assignment.apply_rbac_admin.condition, "ActionMatches{'Microsoft.Authorization/roleAssignments/delete'}"),
      strcontains(azurerm_role_assignment.apply_rbac_admin.condition, "@Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}"),
      strcontains(azurerm_role_assignment.apply_rbac_admin.condition, "@Resource[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'}"),
    ])
    error_message = "Condition must constrain both writes and deletes to service principals."
  }
  assert {
    condition = alltrue([
      for id in [azurerm_user_assigned_identity.apply.principal_id, azurerm_user_assigned_identity.plan.principal_id] :
      strcontains(azurerm_role_assignment.apply_rbac_admin.condition, id)
    ])
    error_message = "Condition must exclude both pipeline identities."
  }
  assert {
    condition = alltrue([
      for r in data.azurerm_role_definition.apply_assignable :
      strcontains(azurerm_role_assignment.apply_rbac_admin.condition, r.role_definition_id)
    ])
    error_message = "Every allow-listed role must appear in the condition."
  }
}

run "rejects_owner_on_allow_list" {
  command = plan

  variables {
    apply_assignable_roles = ["Reader", "Owner"]
  }

  expect_failures = [var.apply_assignable_roles]
}

# A role whose permissions include roleAssignments/write must be refused even
# if its name looks harmless (for example a custom role).
run "rejects_role_that_can_grant_access" {
  command = plan

  variables {
    apply_assignable_roles = ["Innocent Looking Custom Role"]
  }

  override_data {
    target = data.azurerm_role_definition.apply_assignable["Innocent Looking Custom Role"]
    values = {
      role_definition_id = "custom-role"
      permissions = [{
        actions           = ["Microsoft.Authorization/roleAssignments/write"]
        not_actions       = []
        data_actions      = []
        not_data_actions  = []
        condition         = ""
        condition_version = ""
      }]
    }
  }

  expect_failures = [data.azurerm_role_definition.apply_assignable["Innocent Looking Custom Role"]]
}
