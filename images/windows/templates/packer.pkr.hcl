################################################################################
# Packer plugin requirements
# This file is auto-loaded by Packer and declares required plugins
################################################################################

packer {
  required_plugins {
    azure = {
      # Pinned (2026-12-01, B4.5 GitHub OIDC login). v2.6.5 is what every
      # build since 2026-10-28 already installed. Its GitHub OIDC path
      # (oidc_request_url + oidc_request_token) goes through go-azure-sdk
      # sdk/auth: CachedAuthorizer.Token renews a due token through
      # GitHubOIDCAuthorizer.Token, which fetches a fresh GitHub ID token
      # (githubAssertion) each time, so builds over 1 h keep their Azure token.
      # Re-read those functions before bumping this pin.
      version = "= 2.6.5"
      source  = "github.com/hashicorp/azure"
    }
  }
}
