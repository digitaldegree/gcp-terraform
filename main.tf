# -----------------------------------------------------------------------------
# Variables make this template reusable.
# - project ID and region are used to configure the GCP provider.
# - GitHub repo full name is used to configure the GitHub Workload Identity Provider.
# -----------------------------------------------------------------------------
variable "gcp_project_id" {
  type        = string
  description = "The GCP project ID to deploy resources into."
}

variable "gcp_region" {
  type        = string
  description = "The GCP region for the Artifact Registry."
  default     = "us-central1"
}

variable "github_repo_full_name" {
  type        = string
  description = "The full name of the GitHub repository (e.g., 'automate6500/mascot-api')."
}

# -----------------------------------------------------------------------------
# Local variables derived from github_repo_full_name
# -----------------------------------------------------------------------------
locals {
  github_owner = split("/", var.github_repo_full_name)[0]
  github_repo  = split("/", var.github_repo_full_name)[1]
}

# This provider block configures the Google Cloud provider.
# Infrastructure Manager will automatically authenticate, so no
# explicit credentials are needed here.
terraform {
  required_providers {
    google = {
      source = "hashicorp/google"
    }
  }
}

# The `gcp` provider is configured with the project and region.
provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
}

# -----------------------------------------------------------------------------
# Workload Identity Pool for GitHub Actions allows for federated identity management.
# -----------------------------------------------------------------------------
resource "google_iam_workload_identity_pool" "github_pool" {
  project                   = var.gcp_project_id
  workload_identity_pool_id = "github-pool"
  display_name              = "GitHub Actions Pool"
}

# This resource creates a provider within the pool, linking it to GitHub's OIDC.
# https://docs.github.com/en/actions/concepts/security/openid-connect
# The attribute condition filters for specific repository owners
resource "google_iam_workload_identity_pool_provider" "github_provider" {
  project                            = var.gcp_project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github_pool.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-provider"
  display_name                       = "GitHub Actions Provider"

  oidc {
    issuer_uri        = "https://token.actions.githubusercontent.com"
    allowed_audiences = ["${local.github_repo}"]
  }

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.actor"      = "assertion.actor"
    "attribute.repository" = "assertion.repository"
  }

  attribute_condition = "assertion.repository_owner=='${local.github_owner}'"
}

# -----------------------------------------------------------------------------
# Service Account
# -----------------------------------------------------------------------------
resource "google_service_account" "service_account" {
  project      = var.gcp_project_id
  account_id   = "${local.github_repo}-service-account"
  display_name = "GitHub Actions Service Account for the ${local.github_repo}"
}

# -----------------------------------------------------------------------------
# Artifact Registry
# -----------------------------------------------------------------------------
resource "google_artifact_registry_repository" "artifact_registry_repository" {
  project       = var.gcp_project_id
  location      = var.gcp_region
  repository_id = local.github_repo
  format        = "DOCKER"
  description   = "Repository for ${var.github_repo_full_name}"
}

# -----------------------------------------------------------------------------
# IAM Bindings (Permissions)
# -----------------------------------------------------------------------------
# Binds the `artifactregistry.writer` role at the project level.
resource "google_project_iam_member" "artifact_writer" {
  project = var.gcp_project_id
  role    = "roles/artifactregistry.writer"
  member  = "serviceAccount:${google_service_account.service_account.email}"
}

# Binds the `run.admin` role at the project level.
resource "google_project_iam_member" "run_admin" {
  project = var.gcp_project_id
  role    = "roles/run.admin"
  member  = "serviceAccount:${google_service_account.service_account.email}"
}

# Binds the `iam.serviceAccountUser` role to the default Compute Engine Service Account.
resource "google_service_account_iam_member" "compute_sa_user" {
  service_account_id = "projects/${var.gcp_project_id}/serviceAccounts/${var.gcp_project_id}-compute@developer.gserviceaccount.com"
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.service_account.email}"
}

# Binds the `iam.workloadIdentityUser` role on the new service account,
# linking it to the Workload Identity Provider.
resource "google_service_account_iam_member" "workload_identity_user" {
  service_account_id = google_service_account.service_account.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github_pool.name}/attribute.repository/${var.github_repo_full_name}"
}

# -----------------------------------------------------------------------------
# Outputs contain the values that need to be added as secrets in the
# GitHub repository settings for GitHub Actions.
# -----------------------------------------------------------------------------
output "GCP_PROJECT_ID" {
  value = var.gcp_project_id
}

output "GCP_REGION" {
  value = var.gcp_region
}

output "GCP_REGISTRY_NAME" {
  value = google_artifact_registry_repository.repo.repository_id
}

output "GCP_SERVICE_ACCOUNT" {
  value = google_service_account.service_account.email
}

output "GCP_WORKLOAD_IDENTITY_PROVIDER" {
  value = google_iam_workload_identity_pool_provider.github_provider.name
}
