output "vm_external_ip" {
  description = "IP externa de la VM"
  value       = google_compute_instance.vm.network_interface[0].access_config[0].nat_ip
}

output "jenkins_url" {
  description = "URL de Jenkins (si se instaló)"
  value       = var.install_jenkins ? "http://${google_compute_instance.vm.network_interface[0].access_config[0].nat_ip}:8080" : null
}

# Comando para obtener la contraseña inicial de Jenkins
output "jenkins_initial_password_command" {
  description = "Usa este comando para leer la clave inicial de Jenkins"
  value       = var.install_jenkins ? "gcloud compute ssh ${var.vm_name} --zone ${var.zone} --project ${var.project_id} --command='sudo cat /var/lib/jenkins/secrets/initialAdminPassword'" : null
}

# Si definiste un admin explícito, los mostramos (password es sensitive)
output "jenkins_admin_user" {
  value       = var.jenkins_admin_password != null ? var.jenkins_admin_user : null
  description = "Usuario admin de Jenkins (si se configuró)"
  sensitive   = true
}

output "jenkins_admin_password" {
  value       = var.jenkins_admin_password != null ? var.jenkins_admin_password : null
  sensitive   = true
  description = "Password admin de Jenkins (si se configuró)"
}

# Cloud SQL
output "sql_connection_name" {
  description = "Connection name: project:region:instance"
  value       = var.enable_sql ? google_sql_database_instance.pg[0].connection_name : null
}

output "sql_public_ip" {
  description = "IP pública de la instancia (si habilitada)"
  value       = var.enable_sql ? google_sql_database_instance.pg[0].public_ip_address : null
}

output "sql_db_name" {
  value = var.enable_sql ? google_sql_database.pg_db[0].name : null
}

output "sql_user" {
  value = var.enable_sql ? google_sql_user.pg_user[0].name : null
}

output "sql_password" {
  description = "Solo se muestra si no definiste sql_user_password"
  sensitive   = true
  value       = var.enable_sql && var.sql_user_password == null ? random_password.sql_pwd[0].result : var.sql_user_password
}

# Artifact Registry
output "artifact_repo_url" {
  description = "URL base del repo (Docker u otros)"
  value = var.enable_artifact ? (
    (var.artifact_format == "docker")
    ? "${(var.artifact_location != null ? var.artifact_location : var.region)}-docker.pkg.dev/${var.project_id}/${var.artifact_repo_name}"
    : "${(var.artifact_location != null ? var.artifact_location : var.region)}-pkg.dev/${var.project_id}/${var.artifact_repo_name}"
  ) : null
}

# Bucket
output "bucket_name" {
  description = "Nombre del bucket (globalmente único)"
  value       = var.enable_bucket ? google_storage_bucket.bucket[0].name : null
}

output "bucket_location" {
  description = "Ubicación del bucket"
  value       = var.enable_bucket ? google_storage_bucket.bucket[0].location : null
}

output "bucket_url_gs" {
  description = "URL gs:// del bucket"
  value       = var.enable_bucket ? "gs://${google_storage_bucket.bucket[0].name}" : null
}
