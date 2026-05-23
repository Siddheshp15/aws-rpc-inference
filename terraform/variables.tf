variable "aws_region" {
  default = "us-east-1"
}

variable "project_name" {
  default = "alchemyst-devops"
}

# Free tier eligible
variable "instance_type" {
  default = "t3.micro"
}

variable "ami_id" {
  # Ubuntu 22.04 LTS in us-east-1
  default = "ami-0c7217cdde317cfec"
}
