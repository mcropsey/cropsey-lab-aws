#!/bin/bash
# Package hv-rocky-linux-1's custom scripts/services into the homelab.yaml overlay layout:
#   overlay/hv-rocky-linux-1/{files/...,systemd/,crontab,bootstrap.sh}
# Upload afterwards with:
#   aws s3 sync overlay/ s3://<OverlayBucket output>/
# then on the AWS host:  sudo lab-overlay
# Re-run any time; it rebuilds the bundle from the live files on this box.
#
# Deliberately NOT included: the AI agents (agenthub, labagents: labinventory/servicemap/
# servicemap-web/labwatch/cvewatch/patchwatch, secnews), their dashboards, and any personal
# credentials. The build aborts if credential markers show up in the bundle.
set -euo pipefail
cd "$(dirname "$0")"
OUT=overlay/hv-rocky-linux-1
rm -rf "$OUT"; mkdir -p "$OUT/files" "$OUT/systemd"

EXCL=(--exclude=.git --exclude=.venv --exclude=venv --exclude=__pycache__ --exclude=node_modules
      --exclude=logs --exclude='*.log' --exclude='*.bak*' --exclude=data)
copy() { rsync -a "${EXCL[@]}" "$1" "$OUT/files$(dirname "$1")/"; }

mkdir -p "$OUT/files/home/mcropsey" "$OUT/files/opt/monitoring/prometheus" "$OUT/files/opt/monitoring/grafana"
for d in mcp-heartbeat ai-sim juice vampi-traffic-gen dvga-traffic-gen vnotes; do copy /home/mcropsey/$d; done
sudo rsync -a --exclude=archive /opt/monitoring/prometheus/rules "$OUT/files/opt/monitoring/prometheus/"
sudo rsync -a --exclude='Agent Lab' --exclude='Lab Service Map' /opt/monitoring/grafana/dashboards "$OUT/files/opt/monitoring/grafana/"
sudo chown -R "$(id -u):$(id -g)" "$OUT"

for u in mcp-heartbeat mcp-sweep; do cp /etc/systemd/system/$u.service "$OUT/systemd/"; done
crontab -l > "$OUT/crontab"

# home 192.168.1.x -> AWS 10.0.1.x (same last octet) in every text file
grep -rlIZ '192\.168\.1\.' "$OUT" | xargs -0 -r sed -i 's/192\.168\.1\./10.0.1./g'

cat > "$OUT/bootstrap.sh" <<'EOF'
#!/bin/bash
# Runs on the AWS hv-rocky-linux-1 from /opt/lab/overlay (via lab-overlay, as root).
set -x
O=/opt/lab/overlay
dnf -y install python3-pip rsync cronie
systemctl enable --now crond

rsync -a $O/files/opt/ /opt/
rsync -a $O/files/home/mcropsey/ /home/mcropsey/
mkdir -p /home/mcropsey/{juice,vampi-traffic-gen,dvga-traffic-gen}/logs
chown -R mcropsey: /home/mcropsey

# system-python deps for mcp-heartbeat / mcp-sweep / ai-sim
pip3 install requests starlette uvicorn
for d in juice vampi-traffic-gen dvga-traffic-gen ai-sim; do
  [ -f /home/mcropsey/$d/requirements.txt ] || continue
  runuser -u mcropsey -- python3 -m venv /home/mcropsey/$d/.venv
  runuser -u mcropsey -- /home/mcropsey/$d/.venv/bin/pip install -q -r /home/mcropsey/$d/requirements.txt
done

# vnotes (locally built image at home)
if [ -f /home/mcropsey/vnotes/Dockerfile ]; then
  docker build -t vnotes:latest /home/mcropsey/vnotes
  docker run -d --name vnotes --restart unless-stopped -p 8000:8000 -v vnotes-data:/app/data vnotes:latest
fi

# Grafana dashboards + Prometheus rules
chown -R 472:0 /opt/monitoring/grafana/dashboards
chown -R 65534:65534 /opt/monitoring/prometheus/rules
curl -s -X POST localhost:9090/-/reload

cp $O/systemd/* /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now mcp-heartbeat mcp-sweep

# crontab: ai-sim runs; juice/vampi/dvga traffic-gens are commented out because they
# target the public *.cropseyit.com names, i.e. the HOME lab, not this one.
sed -E '/(juice|vampi-traffic-gen|dvga-traffic-gen)\//s/^/# AWS-disabled: /' $O/crontab | crontab -u mcropsey -
EOF
chmod 755 "$OUT/bootstrap.sh"

# guard: no agent code, env secrets, keys or personal addresses may ship
if grep -rlIiE 'mcropsey@(gmail|outlook)\.com|SMTP_PASS|LABWATCH_KEY|CVEWATCH_KEY|PATCHWATCH_KEY|SERVICEMAP_KEY|BEGIN [A-Z ]*PRIVATE KEY' "$OUT" \
   || find "$OUT" \( -name 'labagents*' -o -name 'secnews*' -o -name 'agenthub*' -o -name 'id_*' -o -name '*.pem' \) | grep -q .; then
  echo "ABORT: credential or agent material found in $OUT (listed above)" >&2
  rm -rf "$OUT"; exit 1
fi
echo "bundle: $(du -sh "$OUT" | cut -f1), $(find "$OUT" -type f | wc -l) files - credential scan clean"
