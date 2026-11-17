variable "project" {
  description = "Project name used in resource names and tags"
  type        = string
}

variable "environment" {
  description = "Deployment environment"
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "us-east-1"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of availability zones to use"
  type        = number
  default     = 2
}

variable "plants" {
  description = "Plant sites, one edge gateway each"
  type        = set(string)
  default     = ["plant-a", "plant-b", "plant-c"]
}

# Protects lake data by default; dev.tfvars sets true so destroy can empty the buckets
variable "force_destroy_buckets" {
  description = "Allow terraform destroy to delete non-empty S3 buckets (dev only)"
  type        = bool
  default     = false
}

# Personal values: sensitive so plan output and the CI plan comment redact them
variable "alert_email" {
  description = "Email address to receive alerts"
  type        = string
  sensitive   = true
}

variable "my_ip_cidr" {
  description = "Your public IP in CIDR form, allowed to reach Grafana"
  type        = string
  sensitive   = true
}
