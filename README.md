# cropsey-lab-aws

CloudFormation rebuild of my home lab in AWS: 8 Rocky Linux 9 hosts, 5 Graviton
"Raspberry Pis" on Ubuntu 24.04 (rasp5 + a 4-node microk8s HA cluster), and a
Windows RDP jump box.

## Layout

| Host | Private IP | Role |
|---|---|---|
| hv-rocky-linux-1 | 10.0.1.98 | Prometheus, Loki, Grafana, Alertmanager, cAdvisor |
| hv-rocky-linux-2 | 10.0.1.99 | k3s: nginx, juice-shop, VAmPI (NodePorts 30453/30300/30500) |
| hv-rocky-linux-3 | 10.0.1.100 | Jenkins (Docker-in-Docker), Kong 3.6 (DB-less, podman) |
| hv-rocky-linux-4 | 10.0.1.101 | OWASP crAPI, juice-shop, DVGA, SearXNG, ChromaDB, LiteLLM |
| hv-rocky-linux-5 | 10.0.1.102 | MCP + AI sim host (apps come from the overlay) |
| hv-rocky-linux-6/7 | 10.0.1.103/104 | General purpose |
| utility | 10.0.1.105 | NFS, dnsmasq, chrony, httpd (serves the host bootstrap) |
| rasp5 | 10.0.1.85 | apache2, glances, atop, Docker |
| rk1-rk4 | 10.0.1.75-78 | microk8s 1.29 HA cluster, VAmPI DaemonSet behind ingress |
| jumpbox | 10.0.1.10 | Windows Server 2025, the only inbound path |

The private IPs keep each host's last octet from the home network (192.168.1.98 -> 10.0.1.98).
Every Linux host also gets node_exporter, Grafana Alloy (journald + auditd to Loki),
the SSM agent, and a `mcropsey` user that uses the stack's EC2 key pair.

## Access

The lab runs intentionally vulnerable apps, so nothing is exposed except RDP to the
jump box from `AdminCidr` (the template refuses `0.0.0.0/0`). From the jump box,
"Lab links.html" on the desktop links every service by name; SSH with the key pair.
SSM Session Manager also works on every Linux host with no open ports.

## Deploy

The template is over 51 KB, so it goes through an S3 bucket:

```
aws ec2 describe-images --owners 792107900819 \
  --filters 'Name=name,Values=Rocky-9-EC2-Base-9.*x86_64*' \
  --query 'sort_by(Images,&CreationDate)[-1].[ImageId,Name]'

aws cloudformation deploy --template-file homelab.yaml --stack-name homelab \
  --s3-bucket <a-bucket-you-own> --capabilities CAPABILITY_IAM \
  --parameter-overrides AdminCidr=<your-ip>/32 KeyName=<keypair> RockyAmiId=ami-...
```

Hosts finish setting up 10-20 minutes after the stack completes; each logs to
`/var/log/lab-bootstrap.log`. Set `DeployPis=false` to skip the five ARM hosts.

Rough cost (us-east-1 on-demand): about $1/hour for everything, plus ~$75/month of
gp3 storage. Stop the instances when the lab is idle.

## Custom apps (overlay)

Anything not rebuildable from public images goes in the stack's `OverlayBucket`
output as `s3://<bucket>/<hostname>/`. Each host syncs its folder to
`/opt/lab/overlay` and runs `bootstrap.sh` on first boot; rerun with `sudo lab-overlay`.

`build-overlay-98.sh` builds hv-rocky-linux-1's overlay (MCP heartbeat/sweep, vnotes,
ai-sim and the traffic generators, Grafana dashboards, Prometheus rules) from the live
home host into `overlay/`, rewriting 192.168.1.x to 10.0.1.x. It aborts if credentials
or keys end up in the bundle. `overlay/` is generated and is not committed.

```
./build-overlay-98.sh
aws s3 sync overlay/ s3://<OverlayBucket>/
```

## Not included

- Proprietary pieces: Noname sensor and Kong plugin, custom Jenkins image.
- cloudflared and Twingate: reusing the home tunnel/connector tokens would take over
  the home connections.
- The juice/vampi/dvga cron traffic generators are installed but commented out; they
  target the public `*.cropseyit.com` names, which point at the home lab.
