# Stalwart cluster behind Envoy

Envoy is the only service on mx1 with public ports. It spreads connections over
three Stalwart nodes, which share PostgreSQL, KeyDB and Meilisearch.

| Port | Service |
|---|---|
| 25, 465, 587 | SMTP and submission |
| 110, 995, 143, 993 | POP3 and IMAP |
| 80, 443 | JMAP, WebDAV, admin, and the webmail at `/webmail` |

**TLS ends at Stalwart.** Envoy forwards TCP, so STARTTLS works, and Stalwart
keeps issuing and choosing the certificates of every hosted domain. Envoy cannot
see URLs as a result, and does not need to: Stalwart serves `/webmail` itself, as
a web application (Settings › Web Applications).

## Settings in Stalwart's database

Stalwart keeps these in PostgreSQL, so the deploy does not set them. **Apply them
before the first deploy of this stack.** Without the first one, no connection gets
through.

| Setting | Value | Why |
|---|---|---|
| Network › General, proxy trusted networks | the IPv4 subnet of `app-infra` | Accepts the client address that Envoy sends |
| Cluster › Coordinator | Default | Tells nodes about each other's changes, such as new mail for IMAP IDLE |
| Cluster › Roles, `worker` | all listeners, all tasks but three | Nodes 2 and 3 use it. Otherwise scheduled jobs and push notifications run once per node |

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
- `docker compose ps` shows `stalwart` as healthy. The other nodes and Envoy wait
  for that.
- `docker network inspect app-infra` shows `"EnableIPv6": true`. Without it, Docker
  hides the address of IPv6 clients, and their mail fails SPF.

The first deploy interrupts mail while the containers are replaced. Running
`docker pull` for the Envoy image on the host beforehand shortens that.

## Operations

- **Upgrades** replace one node at a time, each after the previous one is healthy.
- **Envoy's config** is in `containers/stalwart/envoy/`. Envoy applies changes to
  `listeners.yaml` and `clusters.yaml` by itself and keeps the old config when a
  file is invalid; `docker compose logs envoy` shows which.
- **Another node** is a copy of `stalwart-3` with its own hostname and volume.
  Envoy finds it by the `stalwart-nodes` alias.
- **Going back to nginx**: run `docker compose rm -sf envoy stalwart-2 stalwart-3`
  in `/opt/containers/stalwart` first, because the deploy leaves removed services
  running and they hold the ports. Then revert the commit.
