# sql.tf - Cloud SQL Postgres (opcional) con generación de password segura
#
# Control de activación:
#   - var.enable_sql (bool)
# Variables requeridas (definidas en variables.tf):
#   - project_id, region
#   - sql_instance_name, sql_database_name, sql_user_name
#   - sql_user_password (null -> se genera)
#   - sql_tier (p.ej. db-f1-micro), sql_version (p.ej. POSTGRES_15)

# -------------------------------------------------------------------
# Instancia Cloud SQL Postgres
# -------------------------------------------------------------------
resource "google_sql_database_instance" "pg" {
  count            = var.enable_sql ? 1 : 0
  name             = var.sql_instance_name
  project          = var.project_id
  region           = var.region
  database_version = var.sql_version

  settings {
    tier = var.sql_tier

    # Para labs/demos: IP pública habilitada.
    # Para producción, preferir Private IP o Cloud SQL Auth Proxy.
    ip_configuration {
      ipv4_enabled = true
      # authorized_networks = [{ name = "mi-ip", value = "X.X.X.X/32" }]
    }

    activation_policy = "ALWAYS"
    availability_type = "ZONAL"

    backup_configuration {
      enabled = true
    }
  }

  deletion_protection = false
}

# -------------------------------------------------------------------
# Usuario (instancia-level)
# Nota: El usuario NO depende de la base; es intencional.
# -------------------------------------------------------------------
resource "google_sql_user" "pg_user" {
  count    = var.enable_sql ? 1 : 0
  name     = var.sql_user_name
  instance = google_sql_database_instance.pg[0].name
  project  = var.project_id

  # Si sql_user_password es null, usamos el random_password generado abajo
  password = coalesce(var.sql_user_password, try(random_password.sql_pwd[0].result, null))
}

# -------------------------------------------------------------------
# Base de datos por defecto
# - deletion_policy = "DELETE" para que se borre el contenido al destruir
# - depends_on = [google_sql_user.pg_user] asegura que, al destruir,
#   la BD se elimine ANTES que el usuario (evita el error de objetos dependientes)
# -------------------------------------------------------------------
resource "google_sql_database" "pg_db" {
  count           = var.enable_sql ? 1 : 0
  name            = var.sql_database_name
  instance        = google_sql_database_instance.pg[0].name
  project         = var.project_id
  deletion_policy = "DELETE"

  # 👇 Clave para destruir en el orden correcto (DB -> User)
  depends_on = [
    google_sql_user.pg_user
  ]
}

# -------------------------------------------------------------------
# Generación de password si no se entregó uno (evitando caracteres problemáticos)
# -------------------------------------------------------------------
resource "random_password" "sql_pwd" {
  count            = var.enable_sql && var.sql_user_password == null ? 1 : 0
  length           = 20
  special          = true
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "!@#%^*-_=+"
}
