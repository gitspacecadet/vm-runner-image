################################################################################
##  File:  RunAll-ALGo-Tests.ps1
##  Desc:  Run only tests relevant to the AL-Go minimal image.
##         This skips tests for tools not included in toolset-2022-algo.json.
##
##  Note:  Unlike the upstream RunAll-Tests.ps1 which uses Invoke-PesterTests "*",
##         we run a curated list of tests and generate testResults.xml directly.
##         This approach keeps Helpers.psm1 unchanged for easy upstream sync.
##
##  Selection (slim-build F3, 2026-12-03): -Tests / ALGO_TESTS takes a
##         comma-separated subset of the list below; -OutputPath /
##         ALGO_TESTS_OUTPUT sets the NUnit file. Both unset = every test into
##         testResults.xml, as before (base and full builds). The thin build runs
##         the non-docker tests while the smoke container starts (see
##         Smoke-BcContainer.ps1) and the rest after it. A comma string, not an
##         array: powershell.exe -File passes "a,b" as one string.
################################################################################
param(
    [string] $Tests = $env:ALGO_TESTS,
    [string] $OutputPath = $(if ($env:ALGO_TESTS_OUTPUT) { $env:ALGO_TESTS_OUTPUT } else { 'C:\image\tests\testResults.xml' })
)

# Tests to run for AL-Go minimal image
# NOTE: DotnetSDK removed - .NET SDK download hangs on Akamai CDN
# BC containers include their own .NET runtime, AL-Go uses AL compiler from BC artifacts
$algoTests = @(
    "ActionArchiveCache",   # Actions cache
    "BcCache",              # BC container cache
    "CLI.Tools-ALGo",       # Azure CLI, GitHub CLI (AL-Go version - no AWS/Aliyun)
    "Docker-ALGo",          # Docker (without Compose test)
    "Git",                  # Git
    "GitHubRunner",         # GitHub Actions runner pre-installation
    "Node",                 # Node.js
    "PowerShellModules",    # PowerShell modules
    "Shell",                # PowerShell Core
    "Toolset",              # General toolset validation
    "VmssRunnerSetup",      # VMSS runner setup scripts pre-staging
    "WindowsFeatures"       # Windows features
)

# Validate the selection before any import, so a typo fails at once instead of
# silently running fewer tests.
if ($Tests) {
    $selected = @($Tests -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    foreach ($t in $selected) {
        if ($algoTests -notcontains $t) {
            Write-Host "Unknown AL-Go test: $t (known: $($algoTests -join ', '))"
            exit 1
        }
    }
    $algoTests = $selected
}

# Import required modules
# Pester must be imported BEFORE using [PesterConfiguration] type
Import-Module Pester -ErrorAction Stop

# Import ImageHelpers for Update-Environment function
Import-Module ImageHelpers -ErrorAction Stop

# Import TestsHelpers module to register custom Pester operators (ReturnZeroExitCode, etc.)
# NOTE: In Packer build, Helpers.psm1 gets moved to:
#       C:\Program Files\WindowsPowerShell\Modules\TestsHelpers\TestsHelpers.psm1
#       This happens in Phase 3 of build.windows-2022-algo.pkr.hcl
Import-Module TestsHelpers -ErrorAction Stop

# Build the list of test file paths
$testPaths = $algoTests | ForEach-Object { "C:\image\tests\$_.Tests.ps1" }

# Verify all test files exist
$missingTests = $testPaths | Where-Object { -not (Test-Path $_) }
if ($missingTests) {
    Write-Error "Missing test files: $($missingTests -join ', ')"
    exit 1
}

Write-Host "Running AL-Go tests: $($algoTests -join ', ')" -ForegroundColor Cyan

# Configure Pester to run all AL-Go tests and generate testResults.xml
$configuration = [PesterConfiguration] @{
    Run = @{
        Path = $testPaths
        PassThru = $true
    }
    Output = @{
        Verbosity = "Detailed"
        RenderMode = "Plaintext"
    }
    TestResult = @{
        Enabled = $true
        OutputPath = $OutputPath
        OutputFormat = "NUnitXml"
    }
}

# Update environment variables without reboot
Update-Environment

# Run tests with error action stop to catch silent failures
$backupErrorActionPreference = $ErrorActionPreference
$ErrorActionPreference = "Stop"
$results = Invoke-Pester -Configuration $configuration
$ErrorActionPreference = $backupErrorActionPreference

Write-Host "AL-Go tests completed" -ForegroundColor Green

# Verify testResults.xml was generated
if (-not (Test-Path $OutputPath)) {
    Write-Error "An error occurred: $OutputPath not found"
    exit 1
}

# Fail if any tests failed or no tests ran
if (-not ($results -and ($results.FailedCount -eq 0) -and ($results.PassedCount -gt 0))) {
    Write-Error "Test run has failed. Passed: $($results.PassedCount), Failed: $($results.FailedCount)"
    exit 1
}

Write-Host "All $($results.PassedCount) tests passed. Results saved to $OutputPath" -ForegroundColor Green
