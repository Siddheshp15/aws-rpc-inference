Alchemyst AI — DevOps Internship Assignment
1) Summary
> Deployed the [iii quickstart](https://iii.dev/docs/quickstart) inference stack across multiple EC2 VMs on AWS using Terraform. Workers run in a private subnet and communicate with the engine via WebSocket RPC. Only the API gateway is publicly accessible.

2) RPC Flow per request

curl POST /v1/chat/completions  {"messages": [...]}

  -> VM1  iii-http worker          HTTP trigger
  
  -> VM3  caller-worker            inference::get_response    (TypeScript)
  
  -> VM2  inference-worker         inference::run_inference   (Python/LLM)
  
  <-      returns                  {"result": "<model output>"}

VM2 and VM3 have no public IP. They only make outbound WebSocket connections
to VM1 engine on port 49134 across the private subnet.

3) API - Request and Response

**Endpoint:** `POST /v1/chat/completions`
**Request body:**
```json
{
  "messages": [
    { "role": "user", "content": "What is 2 + 2?" }
  ]
}
**curl command:**
```bash
curl -X POST http://<API_GATEWAY_PUBLIC_IP>:3111/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages": [{"role": "user", "content": "What is 2 + 2?"}]}'
```
**Windows PowerShell:**
```powershell
Invoke-RestMethod -Method POST `
  -Uri "http://<API_GATEWAY_PUBLIC_IP>:3111/v1/chat/completions" `
  -ContentType "application/json" `
  -Body '{"messages": [{"role": "user", "content": "What is 2 + 2?"}]}'
```
**Sample response:**
```json
{ "result": "4" }
```
> Screenshots of the working API response are in `Main`.
> During development the math worker version was used to verify the full RPC chain - see Challenges section.

4) Stack

- Cloud: AWS us-east-1
- IaC: Terraform
- OS: Ubuntu 22.04 LTS (t3.micro x3)
- Runtime: iii v0.12.0
- Inference worker: Python 3, transformers, torch, Gemma 270M GGUF (requires t3.large+)
- Caller worker: TypeScript, Node.js 20
- Process manager: systemd

5) Steps

```bash
git clone <your-repo-url>
cd alchemyst-devops/terraform

terraform init
terraform apply -auto-approve
```

Wait 7-8 minutes after apply for all VMs to finish their setup scripts.

### Test

```bash
curl -X POST http://<PUBLIC_IP>:3111/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"messages": [{"role": "user", "content": "Hello"}]}'
### Tear down
```bash
terraform destroy -auto-approve


6) What Changes at 100x Model Size

A 270M model is tiny. At 100x (27B parameters) the architecture changes significantly.

**GPU instances** - A 27B model in fp16 needs around 54GB VRAM. That means at minimum
a p3.8xlarge (4x V100, 64GB VRAM). The inference worker moves to GPU, everything else
stays on CPU.

**Dedicated model server** - Instead of loading the model directly in the Python iii worker,
run vLLM or NVIDIA Triton as a separate process. The iii worker becomes a thin wrapper
calling the inference server over localhost. This separates model lifecycle from worker lifecycle.

**EFS for model weights** - A 27B GGUF file is 15-30GB. Workers downloading it independently
wastes time. Mount EFS with the weights pre-loaded so all replicas share the same file.

**Auto Scaling Group** - GPU inference VMs behind an ASG with custom CloudWatch metrics
(queue depth, GPU utilization). Spot Instances cut costs 60-70% with On-Demand fallback.

**SQS queue** - Add SQS between the HTTP gateway and inference workers to decouple intake
from processing speed and prevent dropped requests during traffic spikes.



7) Challenges

This was not a smooth deploy. Here is what actually happened.

**apt lock on boot** - Ubuntu's unattended-upgrades grabs the apt lock immediately on
first boot, blocking user_data install commands. Fixed by polling lsof on the lock file
before proceeding with any apt-get commands.

**Missing jq** - The iii installer requires jq but Ubuntu 22.04 minimal does not ship
with it. The install failed silently. Fixed by explicitly installing jq first.

**KVM sandbox unavailable on EC2** - iii's worker management uses KVM-based sandboxing.
AWS EC2 runs on KVM but does not expose /dev/kvm to guests, so nested virtualization is
unavailable. Fixed by running workers as plain systemd services with III_URL pointing at
the engine over the private subnet. This satisfies the RPC-over-private-subnet requirement.

**Wrong paths in hiring repo** - The actual repo has inference-worker and caller-worker,
not math-worker. Fixed after inspecting the repo structure on the VM.

**config.yaml format change in iii v0.12** - The engine: top-level key was removed.
Only workers: is valid. Fixed by writing config via Python to avoid heredoc quoting issues.
