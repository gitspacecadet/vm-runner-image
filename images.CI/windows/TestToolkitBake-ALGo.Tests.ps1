################################################################################
##  File:  TestToolkitBake-ALGo.Tests.ps1
##  Desc:  Offline checks for the test toolkit bake (2026-11-30):
##         - packer var bc_include_test_toolkit defaults to "true" and both
##           ALGo builds pass it to Create-BcImage as BC_INCLUDE_TEST_TOOLKIT;
##         - Create-BcImage passes includeTestToolkit to New-BcImage, keeps the
##           my: image name unchanged, and records it in the metadata;
##         - Smoke-BcContainer fails the build when the toolkit was baked but
##           Test Runner / Any / Library Assert are not installed.
##         Measured motive: K3EH-Barcodes "Importing Test Toolkit took 84-93
##         seconds" on every job; BcContainerHelper's import skips apps that
##         are already installed.
##  Run:   Invoke-Pester images.CI/windows
################################################################################

BeforeAll {
    $repoRoot    = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $templateDir = Join-Path $repoRoot 'images\windows\templates'
    $create      = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\build\Create-BcImage.ps1') -Raw
    $smoke       = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\build\Smoke-BcContainer.ps1') -Raw

    function Get-IncludeToolkit([string] $Value) {
        # Same expression as Create-BcImage.ps1, evaluated with a given env value.
        $line = [regex]::Match($create, '(?m)^\$includeTestToolkit = (.+)$').Groups[1].Value
        $env:BC_INCLUDE_TEST_TOOLKIT = $Value
        try { return [bool](Invoke-Expression $line) } finally { Remove-Item Env:\BC_INCLUDE_TEST_TOOLKIT -ErrorAction SilentlyContinue }
    }
}

Describe 'Test toolkit bake wiring' {
    It 'declares bc_include_test_toolkit with default "true"' {
        $v = Get-Content -LiteralPath (Join-Path $templateDir 'variable.windows-algo.pkr.hcl') -Raw
        $v | Should -Match '(?s)variable "bc_include_test_toolkit" \{\s*type\s*=\s*string\s*default\s*=\s*"true"'
    }

    It 'passes BC_INCLUDE_TEST_TOOLKIT to Create-BcImage in <Name>' -ForEach @(
        @{ Name = 'build.windows-2022-algo.pkr.hcl' }
        @{ Name = 'build.windows-2022-algo-bc.pkr.hcl' }
    ) {
        $t = Get-Content -LiteralPath (Join-Path $templateDir $Name) -Raw
        $t | Should -Match '(?s)"BC_INCLUDE_TEST_TOOLKIT=\$\{var\.bc_include_test_toolkit\}",[^\]]*\]\s*scripts\s*=\s*\[\s*"\$\{path\.root\}/\.\./scripts/build/Create-BcImage\.ps1"'
    }

    It 'treats <Value> as <Expected>' -ForEach @(
        @{ Value = 'true';  Expected = $true }
        @{ Value = '';      Expected = $true }
        @{ Value = 'TRUE';  Expected = $true }
        @{ Value = 'false'; Expected = $false }
        @{ Value = 'False'; Expected = $false }
        @{ Value = '0';     Expected = $false }
        @{ Value = 'no';    Expected = $false }
    ) {
        Get-IncludeToolkit $Value | Should -Be $Expected
    }

    It 'passes includeTestToolkit to New-BcImage and records it in the metadata' {
        $create | Should -Match '(?s)\$buildParams = @\{[^}]*includeTestToolkit = \$includeTestToolkit[^}]*\}\s*Write-Host[^\r\n]*\s*New-BcImage @buildParams'
        $create | Should -Match '(?s)\$metadata = \[ordered\]@\{[^}]*includeTestToolkit = \$includeTestToolkit'
    }

    It 'bakes only Test Runner + Framework + Libraries (includeTestLibrariesOnly), not the full Microsoft test suite' {
        # Without it, start.ps1 -includeTestToolkit publishes every Microsoft Tests-* app (161 apps,
        # Build BC Docker Image 36.0 min in verify build 46516282098). AL-Go asks for
        # installTestRunner/Framework/Libraries = includeTestLibrariesOnly (Run-AlPipeline.ps1:1782).
        $create | Should -Match '(?s)\$buildParams = @\{[^}]*includeTestLibrariesOnly = \$includeTestToolkit[^}]*\}'
        $create | Should -Match '(?s)\$metadata = \[ordered\]@\{[^}]*testToolkitScope = '
    }

    It 'keeps the AL-Go image name (no toolkit suffix): my:<type>-<version>-<country>-mt' {
        $create | Should -Match '\$imageTag = "\$type-\$versionTag-\$country-mt"'
        $create | Should -Match '\$imageName = "my"'
    }

    It 'smoke test fails the build when a baked toolkit app is missing' {
        $smoke | Should -Match "if \(\`$metadata\.PSObject\.Properties\['includeTestToolkit'\] -and \`$metadata\.includeTestToolkit\)"
        $smoke | Should -Match "Get-BcContainerAppInfo -containerName \`$containerName -tenant default -tenantSpecificProperties"
        $smoke | Should -Match "foreach \(\`$app in @\('Test Runner', 'Any', 'Library Assert'\)\)"
        $smoke | Should -Match 'throw "\[BC SMOKE\] Test toolkit app'
    }
}
