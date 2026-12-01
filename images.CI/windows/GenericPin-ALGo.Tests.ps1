################################################################################
##  File:  GenericPin-ALGo.Tests.ps1
##  Desc:  Offline checks for the generic BC image pin (2026-12-01).
##         Cause: Get-BestGenericImageName returns the floating tag
##         mcr.microsoft.com/businesscentral:ltsc2022, which Microsoft
##         republishes every 1-3 weeks. New-BcImage rebuilds my: when the
##         generic's 'tag' label differs from the one my: was built on, so
##         after a republish every CI/CD job on a fresh VM rebuilt my:
##         (tf e2e on pin 0045: baked 1.0.2.139, floating 1.0.2.140).
##         Fix: bake on the immutable <osversion>-<tag> name and write it as
##         genericImageName into the machine BcContainerHelper config, which
##         BcContainerHelper loads first in every session (AL-Go included).
##  Run:   Invoke-Pester images.CI/windows
################################################################################

BeforeAll {
    $repoRoot   = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $helperPath = Join-Path $repoRoot 'images\windows\scripts\helpers\BcArtifactHelpers-ALGo.ps1'
    $create     = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\build\Create-BcImage.ps1') -Raw
    $smoke      = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\build\Smoke-BcContainer.ps1') -Raw
    $bcTests    = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\tests\BcCache.Tests.ps1') -Raw
    $module     = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\helpers\ImageHelpers.psm1') -Raw
    . $helperPath
    $floating = 'mcr.microsoft.com/businesscentral:ltsc2022'
}

Describe 'Get-PinnedGenericImageName' {
    It 'builds <repository>:<osversion>-<tag> from docker labels (PSCustomObject)' {
        $labels = '{"maintainer":"Dynamics SMB","osversion":"10.0.20348.5870","tag":"1.0.2.139"}' | ConvertFrom-Json
        Get-PinnedGenericImageName -ImageName $floating -Labels $labels |
            Should -Be 'mcr.microsoft.com/businesscentral:10.0.20348.5870-1.0.2.139'
    }

    It 'accepts a hashtable of labels' {
        Get-PinnedGenericImageName -ImageName $floating -Labels @{ osversion = '10.0.20348.5870'; tag = '1.0.2.140' } |
            Should -Be 'mcr.microsoft.com/businesscentral:10.0.20348.5870-1.0.2.140'
    }

    It 'keeps a registry port and handles an untagged name' {
        Get-PinnedGenericImageName -ImageName 'myreg:5000/bc' -Labels @{ osversion = '10.0.20348.1'; tag = '1.0.0.1' } |
            Should -Be 'myreg:5000/bc:10.0.20348.1-1.0.0.1'
    }

    It 'returns $null when a label is missing, empty or not a 4-part version' -ForEach @(
        @{ Labels = $null }
        @{ Labels = @{} }
        @{ Labels = @{ osversion = '10.0.20348.5870' } }
        @{ Labels = @{ tag = '1.0.2.139' } }
        @{ Labels = @{ osversion = ''; tag = '1.0.2.139' } }
        @{ Labels = @{ osversion = '10.0.20348.5870'; tag = 'latest' } }
        @{ Labels = @{ osversion = '10.0.20348.5870 '; tag = '1.0.2.139;rm' } }
    ) {
        Get-PinnedGenericImageName -ImageName $floating -Labels $Labels | Should -BeNullOrEmpty
    }

    It 'works under Set-StrictMode -Version Latest with a label object lacking the properties' {
        $labels = '{"maintainer":"Dynamics SMB"}' | ConvertFrom-Json
        { Set-StrictMode -Version Latest; Get-PinnedGenericImageName -ImageName $floating -Labels $labels } | Should -Not -Throw
    }
}

Describe 'Set-BcContainerHelperConfigValue' {
    It 'creates the folder and file when missing, UTF-8 without BOM' {
        $path = Join-Path $TestDrive 'new\BcContainerHelper.config.json'
        Set-BcContainerHelperConfigValue -Path $path -Name 'genericImageName' -Value 'mcr.microsoft.com/businesscentral:10.0.20348.5870-1.0.2.139'
        (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).genericImageName |
            Should -Be 'mcr.microsoft.com/businesscentral:10.0.20348.5870-1.0.2.139'
        $bytes = [System.IO.File]::ReadAllBytes($path)
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
    }

    It 'keeps the other keys and replaces only the named one' {
        $path = Join-Path $TestDrive 'merge.json'
        Set-Content -LiteralPath $path -Value '{"bcartifactsCacheFolder":"c:\\bcartifacts.cache","genericImageName":"old","usePsSession":false}'
        Set-BcContainerHelperConfigValue -Path $path -Name 'genericImageName' -Value 'new'
        $cfg = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $cfg.genericImageName | Should -Be 'new'
        $cfg.bcartifactsCacheFolder | Should -Be 'c:\bcartifacts.cache'
        $cfg.usePsSession | Should -BeFalse
    }

    It 'treats an empty file as an empty config' {
        $path = Join-Path $TestDrive 'empty.json'
        Set-Content -LiteralPath $path -Value ''
        Set-BcContainerHelperConfigValue -Path $path -Name 'genericImageName' -Value 'x'
        (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json).genericImageName | Should -Be 'x'
    }

    It 'throws on invalid JSON instead of overwriting it' {
        $path = Join-Path $TestDrive 'bad.json'
        Set-Content -LiteralPath $path -Value '{not json'
        { Set-BcContainerHelperConfigValue -Path $path -Name 'genericImageName' -Value 'x' } | Should -Throw
        Get-Content -LiteralPath $path -Raw | Should -Match '\{not json'
    }
}

Describe 'Create-BcImage generic pin wiring' {
    It 'exports both helpers from ImageHelpers' {
        $module | Should -Match "'Get-PinnedGenericImageName'"
        $module | Should -Match "'Set-BcContainerHelperConfigValue'"
    }

    It 'pins after the floating generic is verified and before the my: build' {
        $verify = $create.IndexOf("Invoke-Section -Name 'Verify generic BC image'")
        $pin    = $create.IndexOf("Invoke-Section -Name 'Pin generic BC image'")
        $build  = $create.IndexOf("Invoke-Section -Name 'Build BC Docker Image'")
        $verify | Should -BeGreaterThan 0
        $pin    | Should -BeGreaterThan $verify
        $build  | Should -BeGreaterThan $pin
    }

    It 'reads the labels of the floating generic and pulls the pinned name' {
        $create | Should -Match "docker inspect --format '\{\{json \.Config\.Labels\}\}' \`$floatingGenericImageName"
        $create | Should -Match 'Get-PinnedGenericImageName -ImageName \$floatingGenericImageName'
        $create | Should -Match 'docker pull \$pinned'
        $create | Should -Match '\$script:genericImageName = \$pinned'
    }

    It 'falls back to the floating tag with a warning when the pin cannot be pulled' {
        $create | Should -Match '(?s)docker pull \$pinned.*if \(\$LASTEXITCODE -ne 0\) \{\s*Write-Warning'
    }

    It 'builds my: on the pinned name' {
        $create | Should -Match 'baseImage = \$genericImageName'
    }

    It 'writes genericImageName into the machine BcContainerHelper config after the build, only when pinned' {
        $build  = $create.IndexOf("Invoke-Section -Name 'Build BC Docker Image'")
        $config = $create.IndexOf("Invoke-Section -Name 'Pin generic in BcContainerHelper config'")
        $config | Should -BeGreaterThan $build
        $create | Should -Match ([regex]::Escape("C:\ProgramData\BcContainerHelper\BcContainerHelper.config.json"))
        $create | Should -Match "Set-BcContainerHelperConfigValue -Path \`$bchConfigPath -Name 'genericImageName' -Value \`$genericImageName"
        $create | Should -Match 'if \(\$genericImageName -eq \$floatingGenericImageName\)'
    }

    It 'records the pin in the metadata' {
        $create | Should -Match 'genericImage = \$genericImageName'
        $create | Should -Match 'genericImageFloating = \$floatingGenericImageName'
        $create | Should -Match 'genericPinned = '
    }
}

Describe 'In-image checks of the pin' {
    It 'Smoke-BcContainer fails when New-BcContainer rebuilt the baked my: image' {
        $smoke | Should -Match "docker image inspect --format '\{\{\.Id\}\}' \`$imageName"
        $smoke | Should -Match '(?s)\$imageIdBefore.*New-BcContainer @newContainerParams.*\$imageIdAfter.*-ne \$imageIdBefore.*throw'
    }

    It 'BcCache.Tests checks that a fresh session resolves the pinned generic' {
        $bcTests | Should -Match 'It "BcContainerHelper resolves the pinned generic image"'
        $bcTests | Should -Match 'Get-BestGenericImageName'
        $bcTests | Should -Match 'genericPinned'
    }
}
