# 🧩 Homelab Ansible Playbooks

Playbooks for keeping a small homelab up to date and healthy: Ubuntu hosts in a
Docker Swarm, a Proxmox VE hypervisor and an OpenWrt router. They are written
for [Semaphore](https://semaphoreui.com/) but run fine with plain
`ansible-playbook`.

Design rules:

- **One summary per run.** Every maintenance playbook sends exactly one message
  to an [ntfy](https://ntfy.sh/) topic. A relay (for example an n8n workflow
  that subscribes to the topic) forwards it to Telegram or wherever you like.
- **Switched-off hosts don't fail the run.** A reachability gate runs first;
  hosts that don't answer are skipped and listed as "skipped" in the summary.
  A VM whose hypervisor is down is skipped without an SSH attempt.
- **Report first, change second.** Nothing reboots automatically. Proxmox
  updates are a report unless you ask for them. OpenWrt is report-only unless
  you name the packages.
- **Swarm-safe.** Swarm managers are patched one at a time and the play waits
  until the node is back before moving on.

---

## 📁 Layout

```
ansible.cfg                     roles path, forks, timeouts
inventories/example/            example inventory + variables (copy, don't edit in place)
roles/notify/                   publish one message to ntfy
roles/apt_patch/                apt dist-upgrade with lock wait + result fact
roles/baseline/                 common host settings (time zone, journald, Docker logs, ...)
roles/alloy/                    install Grafana Alloy, sync per-host config + drop-ins
common/
  reachability-gate.yaml        imported first by the other playbooks
  health-report.yaml            weekly read-only health check
  health-check-daily.yaml       daily check that only messages when something is wrong
  baseline.yaml                 drift check against the baseline (apply with baseline_apply=true)
  rolling-reboot.yaml           reboot hosts that need it, one at a time, Swarm drain first
  maint-diskspace.yaml          disk check only (wrapper around health-report)
  maint-reboot-required.yaml    pending-reboot report (wrapper around health-report)
  maint-reboot.yaml             manual reboot, one host at a time
  run-script.yaml               run an existing remote script, report the result
  config-add-sshkey.yaml        create a user and install an SSH key
  setup-ansible-sudoers.sh      one-time: passwordless sudo for the automation user
ubuntu/
  upd-upgrade-apt.yaml          weekly patch run (apt dist-upgrade, Swarm-safe)
  inst-zsh.yaml
proxmox/
  pve-update.yaml               Proxmox VE update report, optional minor updates
  inst-vm-core.yaml             qemu-guest-agent + nfs-common for VMs
docker/
  maint-docker-clean.yaml       prune unused images older than 7 days
  inst-docker-ubuntu.yaml       install Docker Engine from Docker's repo
monitoring/
  alloy.yaml                    Grafana Alloy install + config sync (--check --diff = drift)
openwrt/
  upd-opkg.yaml                 package report (opkg or apk), optional allow-list upgrade
storage/
  snapraid.yaml                 SnapRAID checks (mounts, lock, parity space, diff threshold),
                                then starts sync + scrub on the host as a systemd unit and returns
  files/snapraid-run.sh         the runner of that unit; sends the final ntfy summary itself
archive/                        retired playbooks, kept for reference
```

## 🗂️ Inventory groups

The playbooks rely on these groups (see `inventories/example/hosts.yml`):

| Group | Used for |
|---|---|
| `patchable` | Debian/Ubuntu hosts that get apt updates |
| `swarm_managers` | Swarm managers: patched one at a time, Swarm health checks |
| `swarm_workers` | Swarm workers |
| `docker_hosts` | Docker image cleanup |
| `proxmox` | Proxmox VE hosts (own playbook, never the generic apt run) |
| `appliances` | appliance OSes such as TrueNAS: never apt |
| `openwrt` | OpenWrt routers |
| `snapraid` | hosts with a SnapRAID array |

Host var `hypervisor: <inventory name>` on a VM lets the gate skip it quickly
when its hypervisor is down.

Keep your real inventory out of this repository (for example inline in Semaphore).

## 🔔 Notifications

Set the ntfy server as an extra var or environment variable:

| Variable | Environment | Default |
|---|---|---|
| `notify_ntfy_server` | `NTFY_SERVER` | *(empty: summary only in the log)* |
| `notify_ntfy_topic` | `NTFY_TOPIC` | `ansible` |
| `notify_ntfy_token` | `NTFY_TOKEN` | *(none)* |

The message is published as JSON (title, message, priority, tags). Dry runs
(`--check`) still send their summary, prefixed with `[dry run]`.

## ⚙️ Usage

```bash
ansible-galaxy collection install -r collections/requirements.yml

# weekly patch run, dry run first
ansible-playbook -i inventory.yml ubuntu/upd-upgrade-apt.yaml --check
ansible-playbook -i inventory.yml ubuntu/upd-upgrade-apt.yaml

# health report
ansible-playbook -i inventory.yml common/health-report.yaml

# Proxmox: report, then apply minor updates
ansible-playbook -i inventory.yml proxmox/pve-update.yaml
ansible-playbook -i inventory.yml proxmox/pve-update.yaml -e pve_apply=true

# baseline: drift report, then apply
ansible-playbook -i inventory.yml common/baseline.yaml -e baseline_timezone=Europe/Berlin
ansible-playbook -i inventory.yml common/baseline.yaml -e baseline_timezone=Europe/Berlin -e baseline_apply=true

# reboot the hosts that need it, one at a time (keep the automation host out)
ansible-playbook -i inventory.yml common/rolling-reboot.yaml -e '{"reboot_exclude": ["manager-2"]}'

# Alloy: compare, then sync from a folder with <host>/alloy/config.alloy
ansible-playbook -i inventory.yml monitoring/alloy.yaml -e alloy_config_root=/srv/host-configs --check --diff

# SnapRAID: all checks only, then start the run (sync, scrub 10 % older than 10 days)
ansible-playbook -i inventory.yml storage/snapraid.yaml --check
ansible-playbook -i inventory.yml storage/snapraid.yaml
# after checking a large delete yourself
ansible-playbook -i inventory.yml storage/snapraid.yaml -e snapraid_force_sync=true
# work off a scrub backlog in 6-hour windows
ansible-playbook -i inventory.yml storage/snapraid.yaml -e snapraid_sync=false -e snapraid_scrub_plan=new -e snapraid_scrub_max_hours=6

# limit any playbook to a host or group
ansible-playbook -i inventory.yml common/health-report.yaml -e target_group=worker-1
```

`target_group` limits the hosts of every playbook. Patch and cleanup playbooks
still intersect it with their own group (`patchable`, `docker_hosts`, ...), so a
broad `target_group=all` never runs apt on a Proxmox host or an appliance.

## 🧪 Development

```bash
pip install pre-commit && pre-commit install   # yamllint, ansible-lint, gitleaks
ansible-playbook -i inventory.yml <playbook> --syntax-check
```

Never commit secrets, real host names, addresses or internal URLs: this
repository is public.

## 🏁 License

MIT
