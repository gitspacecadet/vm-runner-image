################################################################################
##  File:  ParallelTests-ALGo.Tests.ps1
##  Desc:  Offline checks for the slim-build levers in the thin template
##         (mission vm-image-slim-build, 2026-12-03):
##         - F3: the non-docker image tests run while the smoke container
##           starts; BcCache and Docker-ALGo still run after it. Together the
##           two sets are exactly the curated AL-Go list, so nothing is dropped.
##         - RunAll-ALGo-Tests.ps1 selects tests from env/params, refuses an
##           unknown name, and keeps its default (all tests, testResults.xml)
##           for the base and full builds.
##         - F2a: the payload upload waits 15 s, not 1 min, and keeps retries.
##  Run:   Invoke-Pester images.CI/windows
################################################################################

BeforeAll {
    $repoRoot  = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $testsDir  = Join-Path $repoRoot 'images\windows\scripts\tests'
    $runAll    = Join-Path $testsDir 'RunAll-ALGo-Tests.ps1'
    $smoke     = Join-Path $repoRoot 'images\windows\scripts\build\Smoke-BcContainer.ps1'
    $thinPath  = Join-Path $repoRoot 'images\windows\templates\build.windows-2022-algo-bc.pkr.hcl'
    $thin      = Get-Content -LiteralPath $thinPath -Raw
    $runAllTxt = Get-Content -LiteralPath $runAll -Raw

    # The curated list as RunAll-ALGo-Tests.ps1 declares it.
    $m = [regex]::Match($runAllTxt, '(?s)\$algoTests = @\((.*?)\n\)')
    $curated = @([regex]::Matches($m.Groups[1].Value, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })

    function Get-EnvList([string] $Name) {
        $v = [regex]::Match($thin, '"' + $Name + '=([^"]*)"')
        if (-not $v.Success) { return @() }
        return @($v.Groups[1].Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $parallel = Get-EnvList 'BC_SMOKE_PARALLEL_TESTS'
    $serial   = Get-EnvList 'ALGO_TESTS'
}

Describe 'F3 test split in the thin build' {
    It 'reads the 12-test curated list from RunAll-ALGo-Tests.ps1' {
        $curated.Count | Should -Be 12
        $curated | Should -Contain 'BcCache'
        $curated | Should -Contain 'Docker-ALGo'
    }

    It 'runs the smoke-time set and the after-smoke set, and together they are exactly the curated list' {
        $parallel.Count | Should -BeGreaterThan 0
        $serial.Count | Should -BeGreaterThan 0
        @($parallel | Where-Object { $serial -contains $_ }).Count | Should -Be 0 -Because 'a test must not run twice'
        (@($parallel + $serial) | Sort-Object) -join ',' | Should -Be ((@($curated) | Sort-Object) -join ',')
    }

    It 'keeps every docker-touching test file out of the smoke-time set' {
        foreach ($t in $parallel) {
            $text = Get-Content -LiteralPath (Join-Path $testsDir "$t.Tests.ps1") -Raw
            $text | Should -Not -Match '(?i)docker|bcsmoke' -Because "$t runs while the smoke container is being created"
        }
        $serial | Should -Contain 'BcCache'
        $serial | Should -Contain 'Docker-ALGo'
    }

    It 'cleans up before the smoke, so nothing runs during the WinSxS cleanup' {
        $iCleanup = $thin.IndexOf('Invoke-Cleanup.ps1')
        $iCleanup | Should -BeGreaterThan $thin.IndexOf('Create-BcImage.ps1')
        $iCleanup | Should -BeLessThan $thin.IndexOf('Smoke-BcContainer.ps1')
        $thin.IndexOf('Smoke-BcContainer.ps1') | Should -BeLessThan $thin.IndexOf('RunAll-ALGo-Tests.ps1')
    }

    It 'checks both result files after the tests' {
        $thin | Should -Match 'testResults-parallel\.xml'
        $thin | Should -Match 'BC_SMOKE_TESTS_OUTPUT=\$\{var\.image_folder\}\\\\tests\\\\testResults-parallel\.xml'
        $thin | Should -Match "Test-Path \$\{var\.image_folder\}\\\\tests\\\\testResults\.xml"
        $thin | Should -Match "Test-Path \$\{var\.image_folder\}\\\\tests\\\\testResults-parallel\.xml"
    }
}

Describe 'RunAll-ALGo-Tests.ps1 selection' {
    It 'defaults to all tests and testResults.xml (base and full builds unchanged)' {
        $runAllTxt | Should -Match '(?m)^\s*\[string\]\s*\$Tests\s*=\s*\$env:ALGO_TESTS'
        $runAllTxt | Should -Match 'C:\\image\\tests\\testResults\.xml'
        $runAllTxt | Should -Match '\$env:ALGO_TESTS_OUTPUT'
    }

    It 'refuses an unknown test name before importing any module' {
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $runAll -Tests 'Git,NotATest' 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 1
        $out | Should -Match 'Unknown AL-Go test: NotATest'
    }

    It 'validates names before Import-Module' {
        $runAllTxt.IndexOf('Unknown AL-Go test') | Should -BeLessThan $runAllTxt.IndexOf('Import-Module Pester')
    }
}

Describe 'Smoke-BcContainer.ps1 parallel tests' {
    BeforeAll { $smokeTxt = Get-Content -LiteralPath $smoke -Raw }

    It 'starts RunAll-ALGo-Tests.ps1 in its own process before creating the container' {
        $smokeTxt | Should -Match 'Start-Process'
        $smokeTxt | Should -Match 'RunAll-ALGo-Tests\.ps1'
        $smokeTxt.IndexOf('Start-ParallelTests') | Should -BeLessThan $smokeTxt.IndexOf('New-BcContainer @newContainerParams')
    }

    It 'waits with a timeout and fails the build on a non-zero exit' {
        $smokeTxt | Should -Match 'WaitForExit\('
        $smokeTxt | Should -Match '\.ExitCode'
        $smokeTxt | Should -Match 'Parallel image tests failed'
    }

    It 'still runs the requested tests when the bake is skipped' {
        $skipBlock = [regex]::Match($smokeTxt, '(?s)if \(\$env:BC_CACHE_SKIP.*?\n\}').Value
        $skipBlock | Should -Match 'Complete-ParallelTests'
    }
}

Describe 'F2a payload upload pause' {
    It 'waits 15 s before the upload and keeps 3 retries' {
        $thin | Should -Match '(?s)provisioner "file" \{\s*pause_before = "15s"\s*max_retries\s*=\s*3'
        $thin | Should -Not -Match 'pause_before = "1m0s"'
    }
}

Describe 'Slim-build file hygiene' {
    It '<Name> is ASCII-only and parses' -ForEach @(
        @{ Name = 'images\windows\scripts\tests\RunAll-ALGo-Tests.ps1' },
        @{ Name = 'images\windows\scripts\build\Smoke-BcContainer.ps1' }
    ) {
        $path = Join-Path $repoRoot $Name
        @([IO.File]::ReadAllBytes($path) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        $errs = $null
        [void][Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errs)
        @($errs).Count | Should -Be 0
    }
}
