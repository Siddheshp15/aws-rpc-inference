#!/bin/bash
set -e
exec > /var/log/iii-ts-worker-setup.log 2>&1

echo "=== Starting TypeScript Worker VM setup ==="

ENGINE_IP="${engine_private_ip}"

# ─── System deps ───
apt-get update -y
apt-get install -y curl git unzip build-essential

# ─── Node.js 20 ───
curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
apt-get install -y nodejs

# ─── Install iii ───
curl -fsSL https://install.iii.dev/iii/main/install.sh | sh
export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
echo 'export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"' >> /root/.bashrc

sleep 5

# ─── Get the caller-worker code ───
cd /root
git clone https://github.com/Alchemyst-ai/hiring.git
cp -r /root/hiring/may-2026/devops/quickstart/workers/caller-worker /root/caller-worker

# ─── Patch caller-worker to uncomment HTTP block ───
cat > /root/caller-worker/src/worker.ts << 'TSEOF'
import { Worker } from "@iiidev/worker-sdk";

const worker = new Worker({ worker_id: "caller-worker" });

worker.registerFunction(
  "math::add_two_numbers",
  async (payload: { a: number; b: number }) => {
    const result = await worker.trigger({
      function_id: "math::add",
      payload,
    });
    return result;
  },
);

worker.registerFunction(
  "http::add_two_numbers",
  async (payload: { body: { a: number; b: number } }) => {
    const result = await worker.trigger({
      function_id: "math::add_two_numbers",
      payload: payload.body,
    });
    return {
      status_code: 200,
      body: { c: result.c, running_total: result.running_total },
      headers: { "Content-Type": "application/json" },
    };
  },
);

worker.registerTrigger({
  type: "http",
  function_id: "http::add_two_numbers",
  config: { api_path: "/math/add-two-numbers", http_method: "POST" },
});

worker.start();
TSEOF

# ─── Install Node deps ───
cd /root/caller-worker
npm install

# ─── Wait for engine to be ready ───
echo "Waiting 90s for engine VM to be fully ready..."
sleep 90

# ─── Connect this worker to the engine on VM1 ───
cat > /etc/systemd/system/iii-ts-worker.service << SVCEOF
[Unit]
Description=iii TypeScript Caller Worker
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/root/caller-worker
Environment=PATH=/root/.local/bin:/usr/local/bin:/usr/bin:/bin
Environment=III_ENGINE_URL=ws://$ENGINE_IP:49134
ExecStart=/usr/bin/npx ts-node src/worker.ts
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
SVCEOF

systemctl daemon-reload
systemctl enable iii-ts-worker
systemctl start iii-ts-worker

echo "=== TypeScript Worker VM setup complete ==="
