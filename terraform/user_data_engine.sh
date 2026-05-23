#!/bin/bash
set -e
exec > /var/log/iii-engine-setup.log 2>&1

echo "=== Starting Engine VM setup ==="

# ─── System deps ───
apt-get update -y
apt-get install -y curl git unzip build-essential

# ─── Node.js 20 (needed for TypeScript worker) ───
curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
apt-get install -y nodejs

# ─── Python 3 + pip ───
apt-get install -y python3 python3-pip python3-venv

# ─── Install iii ───
curl -fsSL https://install.iii.dev/iii/main/install.sh | sh
export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
echo 'export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"' >> /root/.bashrc

# Wait for iii to be available
sleep 5

# ─── Create the quickstart project ───
cd /root
iii project init quickstart --template quickstart
cd /root/quickstart

# ─── Patch caller-worker to uncomment HTTP block ───
# The worker.ts ships with the HTTP registration commented out.
# We uncomment it so the HTTP endpoint is live.
cat > /root/quickstart/workers/caller-worker/src/worker.ts << 'TSEOF'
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

# ─── Patch math-worker to uncomment state block ───
cat > /root/quickstart/workers/math-worker/math_worker.py << 'PYEOF'
import logging
from iii_worker import Worker

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

worker = Worker(worker_id="math-worker")

@worker.function("math::add")
def add_handler(payload: dict) -> dict:
    a = payload.get("a", 0)
    b = payload.get("b", 0)
    logger.info(f"math::add called with a={a}, b={b}")
    result = {"c": a + b}

    running_total = worker.trigger(
        {
            "function_id": "state::get",
            "payload": {"scope": "math", "key": "running_total"},
        }
    )
    new_total = (running_total or 0) + result["c"]
    worker.trigger(
        {
            "function_id": "state::set",
            "payload": {"scope": "math", "key": "running_total", "value": new_total},
        }
    )
    result["running_total"] = new_total
    return result

worker.start()
PYEOF

# ─── Start the iii engine ───
# Bind to 0.0.0.0 so workers from private subnet can connect
cat > /root/quickstart/config.yaml << 'CFGEOF'
engine:
  host: 0.0.0.0
  port: 49134
http:
  host: 0.0.0.0
  port: 3111
CFGEOF

# Start engine as background service
cat > /etc/systemd/system/iii-engine.service << 'SVCEOF'
[Unit]
Description=iii Engine
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/root/quickstart
Environment=PATH=/root/.local/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=/root/.local/bin/iii --config config.yaml
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SVCEOF

systemctl daemon-reload
systemctl enable iii-engine
systemctl start iii-engine

echo "=== Engine started, waiting 15s for it to be ready ==="
sleep 15

# ─── Add built-in workers (state + http) ───
cd /root/quickstart
export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"

iii worker add iii-state
sleep 5
iii worker add iii-http
sleep 5

# ─── Add TypeScript caller-worker (runs on this VM) ───
iii worker add ./workers/caller-worker
sleep 10

echo "=== Engine VM setup complete ==="
echo "Waiting for Python worker to connect from private subnet..."
