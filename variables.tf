variable "project_id" {
  description = "ID del proyecto GCP"
  type        = string
}

variable "region" {
  description = "Región GCP (ej: us-east1, us-east4, southamerica-west1)"
  type        = string
  default     = "us-east1"
}

variable "zone" {
  description = "Zona GCP (ej: us-east1-b, us-east4-c)"
  type        = string
  default     = "us-east1-b"
}

variable "machine_type" {
  description = "Tipo de máquina económico: e2-micro | e2-small | e2-medium"
  type        = string
  default     = "e2-small"
  validation {
    condition     = contains(["e2-micro", "e2-small", "e2-medium"], var.machine_type)
    error_message = "machine_type debe ser e2-micro, e2-small o e2-medium."
  }
}

variable "vm_name" {
  description = "Nombre de la VM"
  type        = string
  default     = "dev-vm"
}

variable "install_jenkins" {
  description = "Instalar Jenkins en la VM"
  type        = bool
  default     = false
}

variable "install_docker" {
  description = "Instalar Docker en la VM"
  type        = bool
  default     = false
}

variable "vm_user" {
  description = "Usuario del SO en la imagen (para añadir a grupo docker)"
  type        = string
  default     = "debian"
}

# ---------- Jenkins (admin opcional + firewall 8080) ----------
variable "jenkins_admin_user" {
  description = "Usuario admin inicial de Jenkins (si jenkins_admin_password es null, se usa initialAdminPassword)"
  type        = string
  default     = "admin"
}

variable "jenkins_admin_password" {
  description = "Password admin inicial de Jenkins (si null, NO se crea usuario y se usa el Setup Wizard)"
  type        = string
  sensitive   = true
  default     = null
}

variable "enable_jenkins_firewall" {
  description = "Crear firewall para permitir TCP 8080 a Jenkins"
  type        = bool
  default     = true
}

# ---------- Cloud SQL (Postgres) ----------
variable "enable_sql" {
  description = "Crear instancia Cloud SQL Postgres"
  type        = bool
  default     = false
}

variable "sql_instance_name" {
  description = "Nombre de la instancia Cloud SQL"
  type        = string
  default     = "pg-dev"
}

variable "sql_database_name" {
  description = "Nombre de la base de datos por defecto"
  type        = string
  default     = "photodb"
}

variable "sql_user_name" {
  description = "Usuario Postgres"
  type        = string
  default     = "photouser"
}

variable "sql_user_password" {
  description = "Password del usuario Postgres (si null, se genera uno)"
  type        = string
  sensitive   = true
  default     = null
}

variable "sql_tier" {
  description = "Clase de máquina de Cloud SQL (p.ej. db-f1-micro, db-g1-small, db-custom-1-3840)"
  type        = string
  default     = "db-f1-micro"
}

variable "sql_version" {
  description = "Versión de Postgres (p.ej. POSTGRES_15)"
  type        = string
  default     = "POSTGRES_15"
}

# ---------- Artifact Registry ----------
variable "enable_artifact" {
  description = "Crear repositorio en Artifact Registry"
  type        = bool
  default     = false
}

variable "artifact_repo_name" {
  description = "Nombre del repositorio de Artifact Registry"
  type        = string
  default     = "apps"
}

variable "artifact_format" {
  description = "Formato del repo (docker | maven | npm, etc.)"
  type        = string
  default     = "docker"
}

variable "artifact_location" {
  description = "Ubicación del repo (si null, usa var.region)"
  type        = string
  default     = null
}

# ---------- Cloud Storage (Bucket) ----------
variable "enable_bucket" {
  description = "Crear un bucket de Cloud Storage"
  type        = bool
  default     = false
}

variable "bucket_name" {
  description = "Nombre del bucket (globalmente único). Si null, se genera uno con sufijo aleatorio."
  type        = string
  default     = null
}

variable "bucket_location" {
  description = "Ubicación del bucket (por defecto, la región)"
  type        = string
  default     = null
}

variable "bucket_storage_class" {
  description = "Clase de almacenamiento (STANDARD, NEARLINE, COLDLINE, ARCHIVE)"
  type        = string
  default     = "STANDARD"
}

variable "bucket_versioning" {
  description = "Habilitar versionado de objetos"
  type        = bool
  default     = true
}

variable "bucket_uniform_access" {
  description = "Forzar Uniform Bucket-Level Access"
  type        = bool
  default     = true
}
