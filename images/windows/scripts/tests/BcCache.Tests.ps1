################################################################################
# BcCache.Tests.ps1
# Pester tests to validate Business Central cache was created correctly
#
# BC_CACHE_SKIP=true (Packer var bc_cache_skip) opts out of the my: bake and
# the smoke container, so the cache dir, metadata and my: image never exist.
# Those checks are skipped in that case, and so is BcContainerHelper:
# Create-BcImage.ps1 installs it only when it bakes (it returns before the
# install on BC_CACHE_SKIP), so an L13 base layer has none and the thin
# build's bake installs the latest one. The generic BC image (toolset
# docker.images) is pulled either way, so its checks always run. Truthy values match Create-BcImage.ps1 /
# Smoke-BcContainer.ps1 exactly.
################################################################################

BeforeDiscovery {
    $bcCacheSkip = [bool]($env:BC_CACHE_SKIP -and $env:BC_CACHE_SKIP.ToString().ToLower() -in @('1','true','yes','y'))
}

Describe "Business Central Cache" {
    BeforeAll {
        $cacheDir = "C:\bcartifacts.cache"
        $metadataPath = Join-Path $cacheDir "bc-cache-metadata.json"
    }

    Context "Cache Directory" -Skip:$bcCacheSkip {
        It "Cache directory exists" {
            Test-Path $cacheDir | Should -BeTrue
        }

        It "Cache directory is not empty" {
            (Get-ChildItem $cacheDir -Recurse | Measure-Object).Count | Should -BeGreaterThan 0
        }
    }

    Context "Metadata File" -Skip:$bcCacheSkip {
        It "Metadata file exists" {
            Test-Path $metadataPath | Should -BeTrue
        }

        It "Metadata file is valid JSON" {
            { Get-Content $metadataPath -Raw | ConvertFrom-Json } | Should -Not -Throw
        }

        It "Metadata contains required fields" {
            $metadata = Get-Content $metadataPath -Raw | ConvertFrom-Json
            $metadata.timestampUtc | Should -Not -BeNullOrEmpty
            $metadata.artifactUrl | Should -Not -BeNullOrEmpty
            $metadata.genericImage | Should -Not -BeNullOrEmpty
            $metadata.dockerImage | Should -Not -BeNullOrEmpty
        }
    }

    Context "Docker Images" {
        It "Generic BC image is present" {
            $images = docker images --format "{{.Repository}}:{{.Tag}}"
            $bcImages = $images | Where-Object { $_ -match "businesscentral" }
            $bcImages | Should -Not -BeNullOrEmpty
        }

        It "Custom BC image with 'my' prefix exists" -Skip:$bcCacheSkip {
            $images = docker images --format "{{.Repository}}"
            $myImages = $images | Where-Object { $_ -eq "my" }
            $myImages | Should -Not -BeNullOrEmpty
        }

        It "No stale (untagged) generic BC image is left" -Skip:$bcCacheSkip {
            # O1: an untagged mcr.microsoft.com/businesscentral image costs the
            # first AL-Go job on every fresh VM ~3.5 min in Flush-ContainerHelperCache.
            $tags = @(docker images mcr.microsoft.com/businesscentral --format "{{.Tag}}")
            $tags | Should -Not -Contain '<none>'
        }
    }

    Context "BcContainerHelper Module" -Skip:$bcCacheSkip {
        It "BcContainerHelper module is installed" {
            Get-Module -ListAvailable -Name BcContainerHelper | Should -Not -BeNullOrEmpty
        }

        It "BcContainerHelper module can be imported" {
            { Import-Module BcContainerHelper -Force -ErrorAction Stop } | Should -Not -Throw
        }

        It "BcContainerHelper resolves the pinned generic image" {
            # Generic pin (2026-12-01): when Create-BcImage pinned the generic, a fresh
            # session (as AL-Go's) must resolve the same immutable name the my: image
            # was built on, or New-BcImage rebuilds my: after a generic republish.
            $metadata = Get-Content $metadataPath -Raw | ConvertFrom-Json
            if (-not $metadata.genericPinned) {
                Set-ItResult -Skipped -Because "Create-BcImage could not pin the generic ($($metadata.genericImage))"
                return
            }
            $resolved = powershell -NoProfile -Command "Import-Module BcContainerHelper; Get-BestGenericImageName"
            ($resolved | Select-Object -Last 1) | Should -Be $metadata.genericImage
        }
    }
}
