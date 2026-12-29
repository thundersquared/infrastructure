# Stalwart cluster behind Envoy

Envoy is the only service on mx1 with public ports. It spreads connections over
five Stalwart nodes, which share PostgreSQL, KeyDB and Meilisearch.

| Port | Service |
|---|---|
| 25, 465, 587 | SMTP and submission |
| 110, 995, 143, 993 | POP3 and IMAP |
| 80, 443 | JMAP, WebDAV, admin, and the webmail at `/webmail` |

**TLS ends at Stalwart.** Envoy forwards TCP, so STARTTLS works, and Stalwart
keeps issuing and choosing the certificates of every hosted domain. Envoy cannot
see HTTPS URLs as a result, and does not need to: Stalwart serves `/webmail`
itself, as a web application (Settings › Web Applications).

**Port 80 redirects to HTTPS.** Three paths still reach Stalwart over plain HTTP:
`/.well-known/acme-challenge/`, for issuing certificates, and the two
`config-v1.1.xml` paths, where mail clients look up their settings.

## Settings in Stalwart's database

Stalwart keeps these in PostgreSQL, so the deploy does not set them. **Apply them
before the first deploy of this stack.** Without the first one, no connection gets
through.

| Setting | Value | Why |
|---|---|---|
| Network › General, proxy trusted networks | the IPv4 subnet of `app-infra` | Accepts the client address that Envoy sends |
| Cluster › Coordinator | Default | Tells nodes about each other's changes, such as new mail for IMAP IDLE |
| Cluster › Roles, `worker` | all listeners, all tasks but three | Nodes 2 to 5 use it. Otherwise scheduled jobs and push notifications run once per node |

Find the subnet with `docker network inspect app-infra`, put it in this plan with
`/` written as `~1`, then run `stalwart-cli apply --file cluster.ndjson`. The plan
is safe to repeat.

```json
{"@type":"update","object":"SystemSettings","value":{"proxyTrustedNetworks/172.18.0.0~116":true}}
{"@type":"update","object":"Coordinator","value":{"@type":"Default"}}
{"@type":"upsert","object":"ClusterRole","matchOn":["name"],"value":{"worker":{"name":"worker","listeners":{"@type":"EnableAll"},"tasks":{"@type":"DisableSome","taskTypes":{"taskScheduler":true,"spamClassifierTraining":true,"pushNotifications":true}}}}}
```

## Check before the first deploy

- The in-memory store is Redis (KeyDB). Stalwart refuses the coordinator otherwise.
- The blob store is not a local file system: each node has its own `/var/lib/stalwart`.
- No listener overrides the proxy trusted networks. An override replaces the
  setting above, so add the subnet there too.
- `docker compose ps` shows `stalwart` as healthy. The deploy waits for that before
  it starts Envoy and the other nodes.
- `docker network inspect app-infra` shows `"EnableIPv6": true`. Without it, Docker
  hides the address of IPv6 clients, and their mail fails SPF. CrowdSec's bans,
  meant for SSH only, would then also reject IPv6 mail from banned addresses.

The first deploy interrupts mail while the containers are replaced. Running
`docker pull` for the Envoy image on the host beforehand shortens that. nginx is
already stopped by then, so if the deploy fails halfway, fix the cause and run it
again, or go back to nginx as described below.

## Operations

- **Upgrades** through the deploy replace one node at a time and stop at the first
  one that does not become healthy. `docker compose up -d` by hand stops all
  changed nodes at once. To do it by hand, run
  `docker compose up -d --wait <service>` for one node after the other.
- **New permissions** reach the default roles by themselves. `stalwart` is upgraded
  first and adds them on startup (`STALWART_UPDATE_ROLE_PERMISSIONS`); the other
  nodes load them when they are upgraded. To keep a permission out of a default
  role, disable it in the role: one that is only removed comes back when `stalwart`
  restarts.
- **Older versions cannot read the new permissions.** Nodes still waiting for their
  upgrade work from their cached roles, but one that restarts on the old version
  answers logins with a 500 and still passes its health check. If a deploy stops
  halfway, finish it soon. Before going back to an older version, remove the new
  permissions from the default roles.
- **Every deploy ends with a port check** and fails when a public port does not
  answer: Stalwart must reply over HTTP and complete a TLS handshake on the other
  ports. It runs on the host, so it does not test the firewall. The ports are in
  `docker_stacks` in the containers role.
- **Envoy's config** is in `containers/stalwart/envoy/`. Envoy applies changes to
  `listeners.yaml` and `clusters.yaml` by itself and keeps the old config when a
  file is invalid; `docker compose logs envoy` shows which.
- **Another node** is a copy of `stalwart-5` with its own hostname and volume, added
  to `rolling` in the containers role. Envoy finds it by the `stalwart-nodes` alias.
  Each node uses up to 32 database connections; PostgreSQL allows 200.

## Going back to nginx

1. In `/opt/containers/stalwart`, run
   `docker compose rm -sf envoy stalwart-2 stalwart-3 stalwart-4 stalwart-5`. The deploy leaves removed
   services running, and Envoy would keep the ports.
2. Let nginx start at boot again: `systemctl enable nginx`.
3. Forget the migration, or a later return to Envoy skips it and finds the ports
   taken:
   `sqlite3 /opt/ansible/migrations.db "DELETE FROM migrations WHERE id = '20261222_0001_retire_nginx_for_envoy'"`
4. Revert the commit and let it deploy. That restores nginx's config and starts it.
