# Identifiers only. Client IDs are not secrets: with federated credentials there
# is no secret to pair them with, and only the trusted GitHub subject can sign
# in as these identities. They go into GitHub environment variables (not
# secrets) along with the tenant and subscription IDs.

output "resource_group_name" {
  description = "Resource group holding state storage and deployment identities."
  value       = azurerm_resource_group.tfstate.name
}

output "storage_account_name" {
  description = "State storage account name."
  value       = azurerm_storage_account.tfstate.name
}

output "container_name" {
  description = "State container name."
  value       = azurerm_storage_container.tfstate.name
}

output "plan_identity_client_id" {
  description = "Client ID of the plan identity (ARM_CLIENT_ID for pull request plans)."
  value       = azurerm_user_assigned_identity.plan.client_id
}

output "apply_identity_client_id" {
  description = "Client ID of the apply identity (ARM_CLIENT_ID for environment-gated applies)."
  value       = azurerm_user_assigned_identity.apply.client_id
}

output "backend_config_file" {
  description = "Path of the generated backend settings file."
  value       = abspath(local_file.backend_hcl.filename)
}
