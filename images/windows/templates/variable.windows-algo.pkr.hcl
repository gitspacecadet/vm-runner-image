################################################################################
# Additional variables for AL-Go runner image
# These extend variable.windows.pkr.hcl with BC-specific options
################################################################################

variable "bc_country" {
  type        = string
  default     = "us"
  description = "Business Central country code for artifact caching"
}

variable "bc_type" {
  type        = string
  default     = "Sandbox"
  description = "Business Central artifact type (Sandbox or OnPrem)"
}

variable "bc_select" {
  type        = string
  default     = "Latest"
  description = "Business Central version selection (Latest, Current, etc.)"
}

variable "source_gallery_image_version" {
  type        = string
  default     = ""
  description = "L13 thin build: gallery version (in gallery_name/source_gallery_image_name) of the base layer to boot. Empty = marketplace source (full build)."
}

variable "source_gallery_image_name" {
  type        = string
  default     = ""
  description = "V5: gallery definition that holds the base layer (T7 separate base definition). Empty = gallery_image_name, the definition the build publishes to."
}

variable "bc_artifact_url" {
  type        = string
  default     = ""
  description = "Explicit BC artifact URL to bake (e.g. https://bcartifacts-exdbf9fwegejdqak.b02.azurefd.net/sandbox/29.1.57326.59168/us). Empty = resolve bc_type/bc_country/bc_select at build time."
}

variable "bc_include_test_toolkit" {
  type        = string
  default     = "true"
  description = "Bake the BC test toolkit (Test Runner, Test Framework, Test Libraries) into the my: image (New-BcImage -includeTestToolkit), so AL-Go's per-job Import-TestToolkit skips the installed apps. 'false' = image without the toolkit."
}

variable "bc_cache_skip" {
  type        = string
  default     = "false"
  description = "Set to 'true' to skip BC caching (faster builds for testing)"
}
