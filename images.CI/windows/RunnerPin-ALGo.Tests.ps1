################################################################################
##  File:  RunnerPin-ALGo.Tests.ps1
##  Desc:  Offline checks for the baked actions/runner version pin (2026-12-11).
##         Cause: Install-GitHubRunner.ps1 resolved releases/latest at build
##         time, so one recipe SHA baked whatever GitHub had just released.
##         Base 1.20261211.1033 (recipe fa4020be) baked 2.339.0, whose
##         config.cmd --runasservice throws PlatformNotSupportedException
##         (ServiceController stub; actions/runner#4929), so no runner came
##         online. Base 1.20261209.1330 (same recipe) baked 2.338.2: fine.
##         Fix: toolset githubRunner.version pins the baked version; empty
##         or 'latest' keeps the old resolve-latest behaviour.
##  Run:   Invoke-Pester images.CI/windows
################################################################################

BeforeAll {
    $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $toolset  = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\toolsets\toolset-2022-algo.json') -Raw | ConvertFrom-Json
    $install  = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\build\Install-GitHubRunner.ps1') -Raw
    $imgTest  = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\tests\GitHubRunner.Tests.ps1') -Raw
    $resolver = Get-Content -LiteralPath (Join-Path $repoRoot 'images.CI\windows\Test-ToolsetResolvers.ps1') -Raw
    # Runner releases known to break this pool. Add one when it happens.
    $knownBad = @('2.339.0')
}

Describe 'toolset-2022-algo githubRunner pin' {
    It 'declares githubRunner.version as an exact x.y.z version' {
        $toolset.githubRunner | Should -Not -BeNullOrEmpty
        $toolset.githubRunner.version | Should -Match '^\d+\.\d+\.\d+$'
    }

    It 'does not pin a release known to break the pool' {
        $knownBad | Should -Not -Contain $toolset.githubRunner.version
    }
}

Describe 'Install-GitHubRunner.ps1 pin wiring' {
    It 'reads the version from the toolset' {
        $install | Should -Match '\(Get-ToolsetContent\)\.githubRunner'
    }

    It 'resolves releases/latest only when no version is pinned' {
        $pinCheck = $install.IndexOf('if ($pinnedVersion')
        $latest   = $install.IndexOf('api.github.com/repos/actions/runner/releases/latest')
        $pinCheck | Should -BeGreaterThan 0
        $latest   | Should -BeGreaterThan $pinCheck
    }

    It 'records whether the version was pinned in runner-metadata.json' {
        $install | Should -Match 'Pinned\s*='
    }

    It 'stays ASCII for PowerShell 5.1' {
        $install | Should -Not -Match '[^\x00-\x7F]'
    }
}

Describe 'image and resolver checks follow the pin' {
    It 'in-image test compares the baked version with the toolset pin' {
        $imgTest | Should -Match 'githubRunner'
        $imgTest | Should -Match 'Baked runner version matches the toolset pin'
    }

    It 'resolver check tests the pinned download URL' {
        $resolver | Should -Match '\.githubRunner\.version'
    }
}
