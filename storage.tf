# Sufijo aleatorio si no se entrega bucket_name
resource "random_id" "bucket_suffix" {
  count       = var.enable_bucket && var.bucket_name == null ? 1 : 0
  byte_length = 3
}

locals {
  bucket_id  = var.bucket_name != null ? var.bucket_name : "${var.project_id}-bucket-${try(random_id.bucket_suffix[0].hex, "000")}"
  bucket_loc = var.bucket_location != null ? var.bucket_location : var.region
}

resource "google_storage_bucket" "bucket" {
  count         = var.enable_bucket ? 1 : 0
  project       = var.project_id
  name          = local.bucket_id
  location      = local.bucket_loc
  storage_class = var.bucket_storage_class

  uniform_bucket_level_access = var.bucket_uniform_access

  versioning {
    enabled = var.bucket_versioning
  }

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age = 365
    }
  }

  force_destroy = true
}

# (Opcional) Website estático:
# resource "google_storage_bucket_website" "website" {
#   count  = var.enable_bucket ? 1 : 0
#   bucket = google_storage_bucket.bucket[0].name
#   main_page_suffix = "index.html"
#   not_found_page   = "404.html"
# }
