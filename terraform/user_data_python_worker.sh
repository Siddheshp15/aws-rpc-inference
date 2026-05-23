#!/bin/bash
set -e
exec > /var/log/iii-python-worker-setup.log 2>&1

echo "=== Starting Python Worker VM setup ==="

ENGINE_IP="${engine_private_ip}"

# ─── System deps ───
apt-get update -y
apt-get install -y curl git python3 python3-pip python3-venv

# ─── Install iii ───
curl -fsSL https://install.iii.dev/iii/main/install.sh | sh
export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
echo 'export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"' >> /root/.bashrc

sleep 5

# ─── Get just the math-worker code ───
# Clone the full repo and copy just the worker we need
cd /root
git clone https://github.com/Alchemyst-ai/hiring.git
cp -r /root/hiring/may-2026/devops/quickstart/workers/math-worker /root/math-worker

# ─── Patch math-worker to enable state ───
cat > /root/math-worker/math_worker.py << 'PYEOF'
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

# ─── Install Python deps ───
cd /root/math-worker
pip3 install iii-worker --break-system-packages 2>/dev/null || pip3 install iii-worker

# ─── Wait for engine to be ready (it takes time to boot) ───
echo "Waiting 90s for engine VM to be fully ready..."
sleep 90

# ─── Connect this worker to the engine on VM1 ───
# The worker SDK reads engine address from env var III_ENGINE_URL
cat > /etc/systemd/system/iii-python-worker.service << SVCEOF
[Unit]
Description=iii Python Math Worker
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/root/math-worker
Environment=PATH=/root/.local/bin:/usr/local/bin:/usr/bin:/bin
Environment=III_ENGINE_URL=ws://$ENGINE_IP:49134
ExecStart=/usr/bin/python3 math_worker.py
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
SVCEOF

systemctl daemon-reload
systemctl enable iii-python-worker
systemctl start iii-python-worker

echo "=== Python Worker VM setup complete ==="
