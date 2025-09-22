locals {
  artifact_loc = var.artifact_location != null ? var.artifact_location : var.region
}

resource "google_artifact_registry_repository" "repo" {
  count         = var.enable_artifact ? 1 : 0
  project       = var.project_id
  location      = local.artifact_loc
  repository_id = var.artifact_repo_name
  description   = "Repo para imágenes/artefactos"
  format        = var.artifact_format
}

# (Opcional) Dar permisos de lectura al SA por defecto de Compute:
# data "google_compute_default_service_account" "default" {
#   project = var.project_id
# }
# resource "google_artifact_registry_repository_iam_member" "puller" {
#   count      = var.enable_artifact ? 1 : 0
#   project    = var.project_id
#   location   = local.artifact_loc
#   repository = google_artifact_registry_repository.repo[0].repository_id
#   role       = "roles/artifactregistry.reader"
#   member     = "serviceAccount:${data.google_compute_default_service_account.default.email}"
# }
