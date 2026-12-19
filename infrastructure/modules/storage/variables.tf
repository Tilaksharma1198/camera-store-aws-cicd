variable "name_prefix" {
  type = string
}

variable "artifact_retention_days" {
  description = "Number of days before artifacts are automatically deleted."
  type        = number
  default     = 90
}

variable "tags" {
  type    = map(string)
  default = {}
}
