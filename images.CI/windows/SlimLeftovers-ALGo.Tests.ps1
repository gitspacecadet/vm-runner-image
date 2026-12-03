################################################################################
##  File:  SlimLeftovers-ALGo.Tests.ps1
##  Desc:  Offline checks for the slim-build leftover removal (mission
##         vm-image-slim-build, operator ruling B1, 2026-12-03):
##         - toolset-2022-algo.json no longer lists the six upstream leftovers
##           (choco dotnet = unpinned .NET Runtime, WSL, VirtualMachinePlatform,
##           Wireless-Networking, DockerMsftProvider, PSScriptAnalyzer);
##         - Hyper-V, Containers and the kept modules stay;
##         - the WSL and WLAN checks in WindowsFeatures.Tests.ps1 run only when
##           the toolset installs those features, so the image test set stays green;
##         - the software report lists exactly the toolset's PowerShell modules.
##  Run:   Invoke-Pester images.CI/windows
################################################################################

BeforeAll {
    $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $toolset  = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\toolsets\toolset-2022-algo.json') -Raw | ConvertFrom-Json
    $featTest = Join-Path $repoRoot 'images\windows\scripts\tests\WindowsFeatures.Tests.ps1'
    $report   = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\docs-gen\Generate-SoftwareReport-ALGo.ps1') -Raw

    # Runs discovery of WindowsFeatures.Tests.ps1 against a given feature list
    # and returns the names of the tests that would run (not skipped).
    function Get-RunnableFeatureTests([string[]] $Features) {
        $global:SlimTestFeatures = @($Features | ForEach-Object { [pscustomobject]@{ name = $_ } })
        function global:Get-ToolsetContent { [pscustomobject]@{ windowsFeatures = $global:SlimTestFeatures } }
        function global:Test-IsWin19 { $false }
        function global:Test-IsWin22 { $true }
        try {
            $cfg = New-PesterConfiguration
            $cfg.Run.Path = $featTest
            $cfg.Run.SkipRun = $true
            $cfg.Run.PassThru = $true
            $cfg.Output.Verbosity = 'None'
            $found = Invoke-Pester -Configuration $cfg
            return @($found.Tests | Where-Object { -not $_.Skip } | ForEach-Object { $_.Name })
        } finally {
            Remove-Item function:global:Get-ToolsetContent, function:global:Test-IsWin19, function:global:Test-IsWin22 -ErrorAction SilentlyContinue
            Remove-Variable -Name SlimTestFeatures -Scope Global -ErrorAction SilentlyContinue
        }
    }
}

Describe 'B1 leftovers are out of toolset-2022-algo.json' {
    It 'drops <Name> from <Key>' -ForEach @(
        @{ Key = 'choco';             Name = 'dotnet' },
        @{ Key = 'windowsFeatures';   Name = 'Microsoft-Windows-Subsystem-Linux' },
        @{ Key = 'windowsFeatures';   Name = 'VirtualMachinePlatform' },
        @{ Key = 'windowsFeatures';   Name = 'Wireless-Networking' },
        @{ Key = 'powershellModules'; Name = 'DockerMsftProvider' },
        @{ Key = 'powershellModules'; Name = 'PSScriptAnalyzer' }
    ) {
        $names = if ($Key -eq 'choco') { @($toolset.choco.common_packages.name) } else { @($toolset.$Key.name) }
        $names | Should -Not -Contain $Name
    }

    It 'keeps Hyper-V, Containers, the dotnet SDKs and the build-time modules' {
        @($toolset.windowsFeatures.name) | Should -Contain 'Containers'
        @($toolset.windowsFeatures.name) | Should -Contain 'Hyper-V'
        @($toolset.windowsFeatures.name) | Should -Contain 'Hyper-V-PowerShell'
        @($toolset.dotnet.versions) | Should -Be @('9.0', '10.0')
        foreach ($m in 'MarkdownPS', 'Pester', 'PowerShellGet', 'PSWindowsUpdate') { @($toolset.powershellModules.name) | Should -Contain $m }
        foreach ($p in '7zip.install', 'jq', 'NuGet.CommandLine', 'vcredist140') { @($toolset.choco.common_packages.name) | Should -Contain $p }
    }
}

Describe 'WindowsFeatures.Tests.ps1 follows the toolset' {
    It 'skips the WSL and WLAN checks when the toolset does not install those features' {
        $run = Get-RunnableFeatureTests @('Containers', 'Hyper-V', 'Hyper-V-PowerShell')
        $run | Should -Not -Contain 'Check WSL is on path'
        $run | Should -Not -Contain 'Check WLAN service is stopped'
        $run | Should -Contain 'Windows Feature <Name> is installed'
    }

    It 'still runs them when the toolset installs the features (upstream toolsets)' {
        $run = Get-RunnableFeatureTests @('Containers', 'Microsoft-Windows-Subsystem-Linux', 'Wireless-Networking')
        $run | Should -Contain 'Check WSL is on path'
        $run | Should -Contain 'Check WLAN service is stopped'
    }
}

Describe 'Software report module list' {
    It 'lists exactly the toolset PowerShell modules' {
        $m = [regex]::Match($report, '(?s)\$algoModules = @\((.*?)\)')
        $listed = @([regex]::Matches($m.Groups[1].Value, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
        ($listed | Sort-Object) -join ',' | Should -Be ((@($toolset.powershellModules.name) | Sort-Object) -join ',')
    }
}
