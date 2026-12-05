#!/bin/bash
# Sets up ONE VM of the two-VM Nginx reverse proxy lab (Fedora / RHEL family).
#
#   VM 1  proxy.test    192.168.100.157   ->  ./setup.sh proxy
#   VM 2  backend.test  192.168.100.158   ->  ./setup.sh backend
#
# Run it from the repo folder as a normal user with sudo rights.
# Build VM 2 (backend) FIRST, then VM 1 (proxy).
#
# Not done by this script (see README, "Prepare both VMs"):
# static IP addresses and hostnames.
set -euo pipefail
cd "$(dirname "$0")"

PROXY_IP="192.168.100.157"
BACKEND_IP="192.168.100.158"
BACKEND_PORT="5000"

usage() {
    echo "Usage: $0 {backend|proxy}"
    echo "  backend   run on VM 2 (backend.test, $BACKEND_IP)"
    echo "  proxy     run on VM 1 (proxy.test,   $PROXY_IP)"
    exit 1
}

# add_hosts_entry <ip> <name>: append to /etc/hosts only if not already there
add_hosts_entry() {
    if ! grep -qE "^[[:space:]]*$1[[:space:]]+$2([[:space:]]|\$)" /etc/hosts; then
        echo "$1 $2" | sudo tee -a /etc/hosts > /dev/null
    fi
}

# ---------------------------------------------------------------- VM 2 ---
setup_backend() {
    echo "==> [VM 2] Name resolution"
    add_hosts_entry 127.0.0.1 backend.test
    add_hosts_entry "$PROXY_IP" proxy.test

    echo "==> [VM 2] Installing Python 3"
    sudo dnf install -y python3

    echo "==> [VM 2] Installing the application to /opt/demo-backend"
    sudo mkdir -p /opt/demo-backend
    sudo install -m 0644 backend/app.py /opt/demo-backend/app.py
    sudo python3 -c "import py_compile; py_compile.compile('/opt/demo-backend/app.py', doraise=True)"

    echo "==> [VM 2] Creating the unprivileged service user"
    id appuser > /dev/null 2>&1 || \
        sudo useradd --system --no-create-home --shell /sbin/nologin appuser
    sudo chown -R appuser:appuser /opt/demo-backend

    echo "==> [VM 2] Writing the systemd unit"
    sudo tee /etc/systemd/system/demo-backend.service > /dev/null << 'UNIT'
[Unit]
Description=Demo backend behind Nginx
After=network.target

[Service]
Type=simple
User=appuser
ExecStart=/usr/bin/python3 /opt/demo-backend/app.py
Restart=on-failure
RestartSec=2

# The app never needs the filesystem, only its listening socket
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true

[Install]
WantedBy=multi-user.target
UNIT

    sudo systemctl daemon-reload
    sudo systemctl enable --now demo-backend
    sudo systemctl restart demo-backend      # pick up any change to app.py
    sudo systemctl status demo-backend --no-pager || true
    ss -tlnp | grep ":$BACKEND_PORT" || echo "WARNING: nothing is listening on port $BACKEND_PORT"

    echo "==> [VM 2] Firewall: only the proxy ($PROXY_IP) may reach port $BACKEND_PORT"
    RULE="rule family=\"ipv4\" source address=\"$PROXY_IP\" port protocol=\"tcp\" port=\"$BACKEND_PORT\" accept"
    if ! sudo firewall-cmd --permanent --query-rich-rule="$RULE" > /dev/null; then
        sudo firewall-cmd --permanent --add-rich-rule="$RULE"
    fi
    sudo firewall-cmd --reload
    sudo firewall-cmd --list-all

    echo
    echo "Backend ready. Next:"
    echo "  - from VM 1:  curl -s http://$BACKEND_IP:$BACKEND_PORT/api/metrics   (must work)"
    echo "  - from host:  curl --max-time 5 http://$BACKEND_IP:$BACKEND_PORT/    (must FAIL)"
    echo "  - then run './setup.sh proxy' on VM 1"
}

# ---------------------------------------------------------------- VM 1 ---
setup_proxy() {
    echo "==> [VM 1] Name resolution"
    add_hosts_entry 127.0.0.1 proxy.test
    add_hosts_entry "$BACKEND_IP" backend.test

    echo "==> [VM 1] Installing Nginx"
    sudo dnf install -y nginx

    echo "==> [VM 1] SELinux: allow Nginx to open upstream connections"
    if command -v setsebool > /dev/null 2>&1; then
        sudo setsebool -P httpd_can_network_connect 1
        getsebool httpd_can_network_connect
    fi

    echo "==> [VM 1] Installing the reverse proxy config"
    sudo install -m 0644 nginx.conf /etc/nginx/conf.d/reverse-proxy.conf
    sudo nginx -t

    echo "==> [VM 1] Starting Nginx"
    sudo systemctl enable --now nginx
    sudo systemctl reload nginx

    echo "==> [VM 1] Firewall: open port 80 only"
    sudo firewall-cmd --permanent --query-service=http > /dev/null || \
        sudo firewall-cmd --permanent --add-service=http
    sudo firewall-cmd --reload
    sudo firewall-cmd --list-all

    echo
    echo "Proxy ready. Test from VM 1:"
    echo "  curl -s http://proxy.test/healthz"
    echo "  curl -s http://proxy.test/api/metrics"
    echo "Then on your host machine add this line to its hosts file:"
    echo "  $PROXY_IP   proxy.test"
}

case "${1:-}" in
    backend) setup_backend ;;
    proxy)   setup_proxy ;;
    *)       usage ;;
esac
