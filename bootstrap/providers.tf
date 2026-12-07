# -----------------------------------------------------------------------------
# Provider configuration
#
# Nothing tenant-specific lives here. Identity comes from `az login` and the
# target subscription from the ARM_SUBSCRIPTION_ID environment variable, so the
# same code deploys unchanged into markor-platform, markor-customer or anyone's
# fork. Think of it as a device config template with no management IPs baked in.
# -----------------------------------------------------------------------------
provider "azurerm" {
  features {}

  # The state account has shared keys disabled (see main.tf), so the provider
  # must talk to the Blob data plane with Entra ID tokens instead of the
  # account key. Without this, any data-plane call would fail with 403.
  storage_use_azuread = true

  # azurerm 5.x registers NO resource providers by default (4.x registered
  # about 60). A fresh pay-as-you-go subscription may not have these two
  # registered yet, so we name exactly the ones this root needs. Least
  # privilege applies to the control plane too: we do not enable APIs we do
  # not use. Microsoft.Authorization (role assignments, locks) is always on.
  # FAST-CHANGING: verify against the azurerm 5.x upgrade guide.
  resource_providers_to_register = [
    "Microsoft.Storage",
    "Microsoft.ManagedIdentity",
  ]
}

provider "random" {}
provider "local" {}
