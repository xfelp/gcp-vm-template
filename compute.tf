#############################################
# compute.tf - VM + Jenkins (startup robusto)
#############################################

resource "google_compute_instance" "vm" {
  name         = var.vm_name
  machine_type = var.machine_type
  zone         = var.zone
  project      = var.project_id

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-11"
      size  = 20
      type  = "pd-standard"
    }
  }

  network_interface {
    network = "default"
    access_config {}
  }

  # Si se instala Jenkins, añadimos la network tag "jenkins"
  tags = var.install_jenkins ? ["http-server", "https-server", "jenkins"] : ["http-server", "https-server"]

  metadata_startup_script = <<-EOT
    #!/bin/bash
    set -euo pipefail

    # ===== Logging =====
    exec > >(tee -a /var/log/startup-script.log) 2>&1
    echo "=== Startup $(date -Is) ==="
    export DEBIAN_FRONTEND=noninteractive

    # ===== Helpers: apt locks & retry =====
    wait_apt() {
      echo "[apt] limpiando locks y deteniendo timers..."
      systemctl stop apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
      systemctl disable apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
      systemctl mask apt-daily.service apt-daily-upgrade.service 2>/dev/null || true
      systemctl stop apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
      systemctl disable apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
      systemctl mask apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
      # matar procesos que puedan sostener locks
      for p in apt apt-get apt-cache unattended dpkg; do pkill -f "$p" 2>/dev/null || true; done
      sleep 2
      for p in dpkg apt; do pkill -9 -f "$p" 2>/dev/null || true; done
      rm -f /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/cache/apt/archives/lock || true
      dpkg --configure -a || true
      apt-get -f install -y || true
    }

    apt_try() {
      local tries=6
      local i=1
      until "$@"; do
        if [ $i -ge $tries ]; then
          echo "[apt] ERROR tras $${tries} intentos: $*"
          return 1
        fi
        echo "[apt] intento $${i}/$${tries} falló, reintentando en 5s..."
        wait_apt
        sleep 5
        i=$((i+1))
      done
    }

    wait_apt
    apt_try apt-get update -y
    apt_try apt-get install -y curl wget ca-certificates gnupg lsb-release unzip git apt-transport-https software-properties-common

    # ===== gcloud (opcional, útil para debugging posterior) =====
    if ! command -v gcloud >/dev/null 2>&1; then
      echo "[gcloud] instalando CLI..."
      curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg | gpg --dearmor -o /usr/share/keyrings/cloud.google.asc
      echo "deb [signed-by=/usr/share/keyrings/cloud.google.asc] http://packages.cloud.google.com/apt cloud-sdk main" >/etc/apt/sources.list.d/google-cloud-sdk.list
      apt_try apt-get update -y
      apt_try apt-get install -y google-cloud-cli
    fi

    # ===== Docker si corresponde =====
    %{if var.install_docker}
    if ! command -v docker >/dev/null 2>&1; then
      echo "[docker] instalando..."
      curl -fsSL https://get.docker.com | sh
      usermod -aG docker ${var.vm_user} || true
      systemctl enable docker
      systemctl start docker
      timeout 40 bash -c 'until docker info >/dev/null 2>&1; do sleep 2; done'
    fi
    %{endif}

    # ===== Jenkins si corresponde =====
    %{if var.install_jenkins}
    echo "[jenkins] instalando Java 17..."
    apt_try apt-get install -y fontconfig openjdk-17-jdk

    echo "[jenkins] limpiando repo/clave previos si existieran..."
    rm -f /etc/apt/sources.list.d/jenkins.list /usr/share/keyrings/jenkins-keyring.asc /etc/apt/keyrings/jenkins-keyring.asc || true

    echo "[jenkins] agregando clave 2023 en /etc/apt/keyrings..."
    install -m 0755 -d /etc/apt/keyrings
    wget -O /etc/apt/keyrings/jenkins-keyring.asc https://pkg.jenkins.io/debian-stable/jenkins.io-2023.key
    chmod 0644 /etc/apt/keyrings/jenkins-keyring.asc

    echo "[jenkins] agregando repo signed-by..."
    cat >/etc/apt/sources.list.d/jenkins.list <<'JENKINS_REPO'
deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/
JENKINS_REPO

    apt_try apt-get update -y
    echo "[jenkins] instalando paquete jenkins..."
    apt_try apt-get install -y jenkins

    # Si hay Docker, agrega el usuario jenkins al grupo
    %{if var.install_docker}
    id -u jenkins &>/dev/null && usermod -aG docker jenkins || true
    %{endif}

    echo "[jenkins] configurando /etc/default/jenkins para 0.0.0.0:8080 y sin wizard..."
    # Forzar puerto y bind
    if grep -q '^HTTP_PORT=' /etc/default/jenkins; then
      sed -i 's/^HTTP_PORT=.*/HTTP_PORT=8080/' /etc/default/jenkins
    else
      echo 'HTTP_PORT=8080' >> /etc/default/jenkins
    fi

    if grep -q '^JENKINS_ARGS=' /etc/default/jenkins; then
      sed -i 's|^JENKINS_ARGS=.*|JENKINS_ARGS="--httpPort=8080 --httpListenAddress=0.0.0.0"|' /etc/default/jenkins
    else
      echo 'JENKINS_ARGS="--httpPort=8080 --httpListenAddress=0.0.0.0"' >> /etc/default/jenkins
    fi

    # Asegurar JAVA_HOME y aumentar memoria un poco
    if ! grep -q '^JAVA_HOME=' /etc/default/jenkins; then
      echo 'JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64' >> /etc/default/jenkins
    fi
    if grep -q '^JAVA_ARGS=' /etc/default/jenkins; then
      sed -i 's|^JAVA_ARGS=.*|JAVA_ARGS="-Djava.awt.headless=true -Xmx768m -Djenkins.install.runSetupWizard=false"|' /etc/default/jenkins
    else
      echo 'JAVA_ARGS="-Djava.awt.headless=true -Xmx768m -Djenkins.install.runSetupWizard=false"' >> /etc/default/jenkins
    fi

    # Crear admin y desactivar Setup Wizard ANTES del primer arranque
    echo "[jenkins] creando init.groovy.d con usuario admin..."
    mkdir -p /var/lib/jenkins/init.groovy.d
    cat >/var/lib/jenkins/init.groovy.d/01-basic-security.groovy <<GROOVY
import jenkins.model.*
import hudson.security.*
import jenkins.install.InstallState

def instance = Jenkins.get()
instance.setInstallState(InstallState.INITIAL_SETUP_COMPLETED)

def hudsonRealm = new HudsonPrivateSecurityRealm(false)
hudsonRealm.createAccount("${var.jenkins_admin_user}", "${var.jenkins_admin_password}")
instance.setSecurityRealm(hudsonRealm)

def strategy = new FullControlOnceLoggedInAuthorizationStrategy()
strategy.setAllowAnonymousRead(false)
instance.setAuthorizationStrategy(strategy)

instance.save()
println("===> Admin user created")
GROOVY
    chown -R jenkins:jenkins /var/lib/jenkins/init.groovy.d

    # Permisos y carpetas
    mkdir -p /var/run/jenkins /var/log/jenkins
    chown -R jenkins:jenkins /var/lib/jenkins /var/run/jenkins /var/log/jenkins

    echo "[jenkins] arrancando servicio..."
    systemctl daemon-reload
    systemctl enable jenkins
    systemctl restart jenkins || systemctl start jenkins || true

    echo "[jenkins] esperando a que escuche en :8080 (hasta 180s)..."
    ok=0
    for i in $(seq 1 90); do
      if ss -ltnp | grep -q ':8080'; then ok=1; break; fi
      sleep 2
      if (( i%10==0 )); then
        echo " - esperando... ($((i*2))s)"; journalctl -u jenkins -n 10 --no-pager || true
      fi
    done
    if [ "$ok" -eq 1 ]; then
      echo "[jenkins] OK en 8080"
    else
      echo "[jenkins] NO levantó en 8080. Últimos logs:"; journalctl -u jenkins -n 100 --no-pager || true
    fi
    %{endif} # install_jenkins

    # ===== Cloud SQL Proxy si corresponde =====
    %{if var.enable_sql}
    if ! command -v cloud-sql-proxy >/dev/null 2>&1; then
      echo "[sql-proxy] instalando v2..."
      wget -O /usr/local/bin/cloud-sql-proxy https://storage.googleapis.com/cloud-sql-connectors/cloud-sql-proxy/v2.11.3/cloud-sql-proxy.linux.amd64
      chmod +x /usr/local/bin/cloud-sql-proxy
    fi
    cat >/etc/systemd/system/cloud-sql-proxy.service <<SQL_SERVICE
[Unit]
Description=Cloud SQL Auth Proxy
After=network-online.target

[Service]
ExecStart=/usr/local/bin/cloud-sql-proxy --port 5432 ${google_sql_database_instance.pg[0].connection_name}
Restart=always
User=root

[Install]
WantedBy=multi-user.target
SQL_SERVICE
    systemctl daemon-reload
    systemctl enable cloud-sql-proxy
    # (lo dejamos habilitado pero no lo arrancamos aquí)
    %{endif}

    echo "=== Startup DONE $(date -Is) ==="
  EOT
}

# ===== Firewall para Jenkins (8080) =====
resource "google_compute_firewall" "jenkins_8080" {
  count   = var.install_jenkins && var.enable_jenkins_firewall ? 1 : 0
  name    = "allow-jenkins-8080"
  project = var.project_id
  network = "default"

  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["jenkins"]
}
