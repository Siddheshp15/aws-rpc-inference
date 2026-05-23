output "api_gateway_public_ip" {
  description = "Public IP of the engine VM — use this to hit the API"
  value       = aws_instance.engine.public_ip
}

output "api_endpoint" {
  description = "Full API endpoint to call"
  value       = "http://${aws_instance.engine.public_ip}:3111/math/add-two-numbers"
}

output "ssh_engine" {
  description = "SSH command to connect to engine VM"
  value       = "ssh -i alchemyst-key.pem ubuntu@${aws_instance.engine.public_ip}"
}

output "python_worker_private_ip" {
  description = "Private IP of Python worker VM"
  value       = aws_instance.python_worker.private_ip
}

output "ts_worker_private_ip" {
  description = "Private IP of TypeScript worker VM"
  value       = aws_instance.ts_worker.private_ip
}

output "curl_test_command" {
  description = "Run this to test the full RPC chain end-to-end"
  value       = "curl -X POST http://${aws_instance.engine.public_ip}:3111/math/add-two-numbers -H 'Content-Type: application/json' -d '{\"a\": 10, \"b\": 20}'"
}
