# Nginx Reverse Proxy (two-VM lab)

A hands-on lab where **Nginx on one VM acts as a reverse proxy for a Python monitoring app running on a second VM**. The app can only be reached through Nginx. Direct access to it from the client machine is blocked by the backend's firewall.

Every claim in this README is backed by a screenshot from my own run of the lab.

---

## Architecture

```mermaid
flowchart LR
    Client["Host machine<br/>192.168.100.32"]
    Proxy["VM 1: Nginx proxy<br/>proxy.test<br/>192.168.100.157:80"]
    App["VM 2: Python monitor<br/>backend.test<br/>192.168.100.158:5000"]

    Client -->|"1. HTTP GET http://proxy.test"| Proxy
    Proxy -->|"2. proxy_pass (second TCP connection)"| App
    Client -.->|"BLOCKED by VM 2 firewall"| App
```

| Machine | Name | Address | Listens on | Reachable from host |
|---|---|---|---|---|
| Host (client) | n/a | 192.168.100.32 | n/a | n/a |
| VM 1 | `proxy.test` | 192.168.100.157 | 0.0.0.0:80 | Yes, port 80 only |
| VM 2 | `backend.test` | 192.168.100.158 | 0.0.0.0:5000 | No, only VM 1 is allowed |

**Environment:** two Fedora Server VMs in VirtualBox, bridged network `192.168.100.0/24`, firewalld, SELinux enabled.

**What happens on one request:**

1. The browser resolves `proxy.test` to `192.168.100.157` and connects to port 80 on VM 1.
2. Nginx opens a *second* TCP connection from VM 1 to `192.168.100.158:5000` and adds the forwarding headers.
3. The backend answers Nginx. In the backend, the TCP peer is the proxy, never the real client.
4. Nginx relays the response to the browser. The real client address reaches the backend only through headers.

---

## Repository structure

```
nginx-reverse-proxy/
├── README.md
├── setup.sh              # automates the setup of each VM (./setup.sh backend | proxy)
├── nginx.conf            # reverse proxy config -> /etc/nginx/conf.d/reverse-proxy.conf (VM 1)
├── backend/
│   └── app.py            # live monitoring dashboard -> /opt/demo-backend/app.py (VM 2)
└── Screenshots/          # evidence from my run (screenshots of each step)
```

---

## Quick start

Do the **Prepare both VMs** steps below first (static IPs and hostnames), then clone this repo on **both** VMs and run the matching role. Build the backend first.

```bash
git clone https://github.com/SushantDhungel/nginx-reverse-proxy.git
cd nginx-reverse-proxy
chmod +x setup.sh
```

```bash
# VM 2 (backend.test)
./setup.sh backend
```

```bash
# VM 1 (proxy.test)
./setup.sh proxy
```

Finally, on your **host** machine, add this to the hosts file (`/etc/hosts` on Linux/macOS, `C:\Windows\System32\drivers\etc\hosts` on Windows, as administrator):

```
192.168.100.157   proxy.test
```

Do **not** add an entry for `backend.test` on the host. The host has no reason to reach the backend, and the isolation test depends on that.

---

## Step-by-step walkthrough

The sections below show what `setup.sh` automates, with the evidence from my run.

### 1. Prepare both VMs

**Find the network connection** (run on both VMs):

```bash
route -n
nmcli -f NAME,DEVICE,TYPE con show
ip -4 addr show
```

| VM 1 | VM 2 |
|---|---|
| ![VM1 network details](Screenshots/01-vm1-network-details.png) | ![VM2 network details](Screenshots/02-vm2-network-details.png) |

**Set static IPs and hostnames:**

```bash
# VM 1
sudo nmcli con mod "Wired connection 1" ipv4.method manual ipv4.addresses 192.168.100.157/24 ipv4.gateway "192.168.100.1"
sudo nmcli con up "Wired connection 1"
sudo hostnamectl set-hostname proxy.test

# VM 2
sudo nmcli con mod "Wired connection 1" ipv4.method manual ipv4.addresses 192.168.100.158/24 ipv4.gateway "192.168.100.1"
sudo nmcli con up "Wired connection 1"
sudo hostnamectl set-hostname backend.test
```

| VM 1 | VM 2 |
|---|---|
| ![VM1 static IP](Screenshots/03-vm1-static-ip-and-hostname.png) | ![VM2 static IP](Screenshots/04-vm2-static-ip-and-hostname.png) |

**Name resolution between the VMs:**

```bash
# VM 1
printf '127.0.0.1 proxy.test\n192.168.100.158 backend.test\n' | sudo tee -a /etc/hosts

# VM 2
printf '127.0.0.1 backend.test\n192.168.100.157 proxy.test\n' | sudo tee -a /etc/hosts
```

| VM 1 | VM 2 |
|---|---|
| ![VM1 hosts file](Screenshots/06-vm1-hosts-file.png) | ![VM2 hosts file](Screenshots/05-vm2-hosts-file.png) |

**Verify the VMs can reach each other** (both pings must succeed before continuing):

| VM 1 pings VM 2 | VM 2 pings VM 1 |
|---|---|
| ![VM1 ping VM2](Screenshots/07-vm1-ping-vm2.png) | ![VM2 ping VM1](Screenshots/08-vm2-ping-vm1.png) |

### 2. VM 2: the backend

`backend/app.py` is a Python dashboard using only the standard library. It serves a live page, a Server-Sent Events stream at `/events`, and a JSON snapshot at `/api/metrics`. Every response includes the **TCP peer** and the **headers Nginx injected**, which is what makes the proxy visible.

**Compile check and foreground run:**

```bash
sudo python3 -c "import py_compile; py_compile.compile('/opt/demo-backend/app.py')"
python3 /opt/demo-backend/app.py
```

![Compile and run](Screenshots/09-vm2-compile-and-run-app.png)

**Smoke test from VM 2 itself.** The peer is `127.0.0.1` and every proxy header is `not set`, because no proxy is involved yet:

```bash
curl -s http://127.0.0.1:5000/api/metrics
```

![Smoke test](Screenshots/10-vm2-smoke-test-api-metrics.png)

**Run it under systemd** as an unprivileged user (`appuser`) with hardening options:

```bash
sudo useradd --system --no-create-home --shell /sbin/nologin appuser
sudo chown -R appuser:appuser /opt/demo-backend
sudo systemctl daemon-reload
sudo systemctl enable --now demo-backend
ss -tlnp | grep 5000
```

The service is `active (running)` and listens on `0.0.0.0:5000`:

![systemd service](Screenshots/11-vm2-systemd-service-running.png)

**Isolate the backend with the firewall.** Only the proxy's IP may connect to port 5000:

```bash
sudo firewall-cmd --permanent --add-rich-rule='rule family="ipv4" source address="192.168.100.157" port protocol="tcp" port="5000" accept'
sudo firewall-cmd --reload
sudo firewall-cmd --list-all
```

![Firewall rich rule](Screenshots/12-vm2-firewall-rich-rule.png)

**Test from VM 1.** The proxy machine is allowed through (`200`), and the backend sees `peer: 192.168.100.157` with `X-Real-IP: not set`, because this request did not go through Nginx:

```bash
curl -s -o /dev/null -w "%{http_code}\n" http://192.168.100.158:5000
curl -s http://192.168.100.158:5000/api/metrics
```

![VM1 reaches backend](Screenshots/13-vm1-reaches-backend-directly.png)

### 3. VM 1: the Nginx reverse proxy

**Install Nginx and allow outbound connections.** On RHEL-family systems SELinux blocks Nginx from connecting to upstreams by default. Skipping this is the most common cause of `502 Bad Gateway`:

```bash
sudo dnf install -y nginx
sudo setsebool -P httpd_can_network_connect 1
getsebool httpd_can_network_connect
```

![SELinux boolean](Screenshots/15-vm1-selinux-boolean.png)

**Install the config, test it, start Nginx:**

```bash
sudo cp nginx.conf /etc/nginx/conf.d/reverse-proxy.conf
sudo nginx -t
sudo systemctl enable --now nginx
sudo systemctl status nginx --no-pager
ss -tlnp | grep :80
```

![Nginx running](Screenshots/16-vm1-nginx-test-and-status.png)

**Check what claims port 80.** The stock server block (`server_name _`) answers requests whose `Host` is not `proxy.test`. My block (`server_name proxy.test`, line 1167 of the full dump) handles requests for `proxy.test`. This is name-based virtual hosting:

```bash
grep -n "include /etc/nginx/conf.d" /etc/nginx/nginx.conf
sudo nginx -T | grep -n "listen\|server_name"
```

![Listen and server_name](Screenshots/17-vm1-nginx-listen-and-server-name.png)

**Open port 80 on VM 1's firewall:**

```bash
sudo firewall-cmd --permanent --add-service=http
sudo firewall-cmd --reload
```

---

## How the Nginx config works

`nginx.conf` defines an `upstream` pointing at the backend, a custom log format, and three locations.

| Piece | Purpose |
|---|---|
| `upstream demo_backend { server 192.168.100.158:5000; keepalive 16; }` | The backend, with a pool of reusable connections |
| `log_format proxy_trace` | Logs `client -> upstream` on every request, so both hops are visible |
| `location /` | Proxies everything to the backend and adds the forwarding headers |
| `location = /events` | Streaming (SSE) endpoint: `proxy_buffering off` and `proxy_read_timeout 1h` so events arrive one per second |
| `location = /healthz` | Answered by Nginx itself (`nginx ok`); never touches the backend |
| `location ~ /\.` | Denies access to hidden files |

**Why each header exists:**

| Header | Purpose |
|---|---|
| `Host $host` | Backend sees the name the client asked for (`proxy.test`), not the upstream name |
| `X-Real-IP`, `X-Forwarded-For` | Carry the real client IP across the proxy hop (otherwise the backend only sees the proxy) |
| `X-Forwarded-Proto` | Tells the backend whether the client used HTTP or HTTPS |
| `Via` | The proxy announces itself |
| `proxy_http_version 1.1` + `Connection ""` | Enables keepalive to the backend |

---

## Verification

**Host reaches the proxy by name** (the host's hosts file maps `proxy.test` to `192.168.100.157`):

```bash
ping -c6 proxy.test
```

![Host pings proxy.test](Screenshots/19-host-ping-proxy-test.png)

**Nginx answers its own health endpoint.** `nginx ok` comes from Nginx directly, with no backend involved:

```bash
curl -s http://proxy.test/healthz
```

![healthz in browser](Screenshots/20-host-browser-healthz.png)

**The full proxied request.** Opening `http://proxy.test/` shows the live dashboard. The evidence panel at the top proves both halves of the proxy flow:

![Dashboard through the proxy](Screenshots/21-host-browser-dashboard.png)

The JSON endpoint shows the same evidence in detail:

```bash
curl -s http://proxy.test/api/metrics
```

![API metrics through the proxy](Screenshots/22-host-browser-api-metrics.png)

| Field | Value | What it proves |
|---|---|---|
| `socket` | `192.168.100.158:5000` | The content comes from VM 2 |
| `peer` | `192.168.100.157` | The backend's connection came from the proxy, not from the client |
| `X-Real-IP` / `X-Forwarded-For` | `192.168.100.32` | The real client address crossed the proxy inside headers |
| `Host` | `proxy.test` | The original hostname was preserved |
| `X-Forwarded-Proto` | `http` | The original scheme was passed on |
| `Via` | `1.1 proxy.test` | The proxy identified itself |

**Compare with the direct request from VM 1** (screenshot 13 above): there `peer` was the same, but `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto`, and `Via` were all `not set`. The difference between the two outputs is exactly what Nginx added.

**The backend cannot be reached directly from the host.** The backend's firewall allows only `192.168.100.157`, so this must fail (timeout or connection refused). The host can still ping VM 2, so the block is at the TCP layer, which is what a firewall policy looks like:

```bash
curl --max-time 5 http://192.168.100.158:5000/
```

![Direct access blocked](Screenshots/14-host-direct-access-blocked.png)

---

## Problem I hit: 504 Gateway Time-out

After starting Nginx, `/healthz` worked, but every request to `/api/metrics` took about 10 seconds and returned **504**:

```bash
curl -s http://proxy.test/healthz
sudo tail -n 3 /var/log/nginx/proxy.test_access.log
```

![504 in the access log](Screenshots/18-vm1-healthz-and-504-wrong-upstream.png)

**Diagnosis:** `/healthz` is answered by Nginx itself, so it worked. The access log (thanks to the custom `proxy_trace` format) showed the upstream address was `192.168.10.224:5000`, the example address from the lab, not my backend. The `request_time` of about 10.0 s matches `proxy_connect_timeout 10s`: Nginx waited for a machine that does not exist on my network.

**Fix:** change the `upstream` to my backend, `192.168.100.158:5000`, then:

```bash
sudo nginx -t && sudo systemctl reload nginx
```

After this, the dashboard and API worked (screenshots 21 and 22).

**Lesson:** a log line that names the upstream address turns "it's slow" into "it's talking to the wrong server". Also, `healthz` working only proves Nginx is up, not that the backend is reachable.

---

## Useful commands

```bash
sudo nginx -t                                 # always test before reload/restart
sudo systemctl reload nginx                   # apply changes without dropping connections
sudo tail -f /var/log/nginx/proxy.test_access.log    # VM 1: client -> upstream
sudo tail -f /var/log/nginx/proxy.test_error.log     # VM 1: connect() failed, timeouts
sudo journalctl -u demo-backend -f            # VM 2: backend log (peer=...)
```

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `504` after ~10 s | `upstream` points at an address that does not answer | Fix the IP in `nginx.conf`, test, reload |
| `502 Bad Gateway` | Backend down, firewall rule missing, or SELinux boolean not set | `systemctl status demo-backend`; `getsebool httpd_can_network_connect` |
| Fedora test page instead of the dashboard | Request reached the default server block | Use `proxy.test`, or `curl -H "Host: proxy.test" http://192.168.100.157/` |
| Name does not resolve on the host | Hosts file not edited (needs admin rights) | Edit it again, then `ping proxy.test` |
| Backend reachable from the host | Rich rule missing or in the wrong firewall zone | `sudo firewall-cmd --list-all` on VM 2 |

## Clean up

```bash
# VM 2
sudo systemctl disable --now demo-backend
sudo rm /etc/systemd/system/demo-backend.service
sudo rm -r /opt/demo-backend

# VM 1
sudo systemctl disable --now nginx
sudo rm /etc/nginx/conf.d/reverse-proxy.conf
```

## What I learned

- A reverse proxy opens a **second TCP connection** to the backend, so the backend sees the proxy as its peer. Headers are the only way to carry the real client IP.
- A firewall rule on the backend makes "clients cannot reach the backend" a network fact, not a convention.
- On RHEL-family systems, SELinux (`httpd_can_network_connect`) is a common hidden cause of 502 errors.
- A custom log format with the upstream address makes proxy problems quick to diagnose.

## Next steps

- Add TLS termination on VM 1 (`listen 443 ssl`) and watch `X-Forwarded-Proto` change to `https`
- Add a second backend to the `upstream` block (load balancing, the next lab)

---

## Credits

Based on Lab 5.1.B (Nginx as a Static Site, Reverse Proxy, and Load Balancing) from https://github.com/techgeek68/DevOps
