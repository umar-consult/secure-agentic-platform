# -----------------------------------------------------------------------------
# Version pinning
#
# Why: providers are third-party code that runs with your Azure credentials.
# Pinning them is the IaC equivalent of pinning firmware on a firewall: you
# decide when to upgrade, after reading the release notes, instead of picking
# up whatever was published last night. The committed .terraform.lock.hcl adds
# checksums on top, so a tampered provider binary fails `terraform init`.
#
# FAST-CHANGING: azurerm ships a minor release most weeks. Verify arguments
# against the docs for the version you pin, not against blog posts or memory.
# The 4.x -> 5.x upgrade changed provider defaults (see providers.tf).
# -----------------------------------------------------------------------------
terraform {
  required_version = ">= 1.10.0, < 2.0.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.9"
    }
  }

  # No backend block on purpose: this root creates the remote backend, so it
  # cannot also live in it (chicken and egg). State stays local and is
  # gitignored. See docs/bootstrap.md for backup and recovery.
}
