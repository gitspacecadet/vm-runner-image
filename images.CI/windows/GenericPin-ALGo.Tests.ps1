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
##         A' (2026-12-03): the thin build always pulls the current floating
##         generic (it used to re-bake whatever the base held) and logs the
##         host/container OS revision pair (Get-OsVersionPair).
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

    It 'pins after the floating generic is refreshed and before the my: build' {
        $verify = $create.IndexOf("Invoke-Section -Name 'Refresh generic BC image'")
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

Describe "Get-OsVersionPair (A', 2026-12-03)" {
    It 'classifies <Relation> for host <HostV> / container <ContainerV>' -ForEach @(
        @{ HostV = '10.0.20348.5873'; ContainerV = '10.0.20348.5873'; Relation = 'same' }
        @{ HostV = '10.0.20348.5873'; ContainerV = '10.0.20348.5990'; Relation = 'container-newer' }
        @{ HostV = '10.0.20348.5873'; ContainerV = '10.0.20348.5773'; Relation = 'container-older' }
        @{ HostV = '10.0.20348.5873'; ContainerV = '10.0.26100.2894'; Relation = 'build-mismatch' }
        @{ HostV = '10.0.20348';      ContainerV = '10.0.20348.5870'; Relation = 'unknown' }
        @{ HostV = '10.0.20348.5873'; ContainerV = '';                Relation = 'unknown' }
    ) {
        $pair = Get-OsVersionPair -HostVersion $HostV -ContainerVersion $ContainerV
        $pair.Relation | Should -Be $Relation
    }

    It 'compares revisions numerically, not as text (5990 > 999)' {
        (Get-OsVersionPair -HostVersion '10.0.20348.999' -ContainerVersion '10.0.20348.5990').Relation | Should -Be 'container-newer'
    }

    It 'builds the marker line used by the log and the pin BOM' {
        (Get-OsVersionPair -HostVersion '10.0.20348.5873' -ContainerVersion '10.0.20348.5870').Line |
            Should -Be 'host=10.0.20348.5873 container=10.0.20348.5870 (container-older)'
        (Get-OsVersionPair -HostVersion $null -ContainerVersion $null).Line |
            Should -Be 'host=unknown container=unknown (unknown)'
    }

    It 'works under Set-StrictMode -Version Latest' {
        { Set-StrictMode -Version Latest; Get-OsVersionPair -HostVersion '10.0.20348.1' -ContainerVersion '10.0.20348.2' } | Should -Not -Throw
    }
}

Describe "Create-BcImage always pulls the current generic (A', 2026-12-03)" {
    BeforeAll {
        $refresh = [regex]::Match($create, "(?s)Invoke-Section -Name 'Refresh generic BC image' -Action \{(.*?)\r?\n\}").Groups[1].Value
    }

    It 'has no skip-if-present branch any more' {
        $create | Should -Not -Match "Invoke-Section -Name 'Verify generic BC image'"
        $create | Should -Not -Match 'pulled via toolset'
    }

    It 'pulls the floating generic unconditionally, before any branch' {
        $refresh | Should -Not -BeNullOrEmpty
        $pull = $refresh.IndexOf('docker pull $genericImageName')
        $firstIf = $refresh.IndexOf('if (')
        $pull | Should -BeGreaterThan 0
        $pull | Should -BeLessThan $firstIf
    }

    It 'times the pull and logs it' {
        $refresh | Should -Match 'Stopwatch'
        $refresh | Should -Match 'Generic pull took'
    }

    It "falls back to the base's copy with a warning, and fails only with no copy" {
        $refresh | Should -Match '(?s)elseif \(\$existingImage\) \{\s*Write-Warning'
        $refresh | Should -Match '(?s)else \{\s*throw "Failed to pull generic BC image'
    }

    It 'logs the host/container OS pair after the pin and before the my: build' {
        $pin   = $create.IndexOf("Invoke-Section -Name 'Pin generic BC image'")
        $pair  = $create.IndexOf('Get-OsVersionPair -HostVersion $hostOsFull -ContainerVersion $containerOsVersion')
        $build = $create.IndexOf("Invoke-Section -Name 'Build BC Docker Image'")
        $pair  | Should -BeGreaterThan $pin
        $build | Should -BeGreaterThan $pair
        $create | Should -Match ([regex]::Escape('Write-Host "[BC CACHE] OS pair: $($osPair.Line)"'))
        $create | Should -Match "docker image inspect --format '\{\{\.OsVersion\}\}' \`$genericImageName"
        $create | Should -Match "Name UBR"
    }

    It 'adds no hard container <= host guard (operator ruling): container-newer only warns' {
        $create | Should -Match "(?s)if \(\`$osPair\.Relation -eq 'container-newer'\) \{\s*Write-Warning"
        $create | Should -Not -Match "(?s)Relation -eq 'container-newer'\) \{\s*throw"
    }

    It 'records the pair in the metadata' {
        $create | Should -Match 'hostOsVersionFull = \$osPair\.Host'
        $create | Should -Match 'containerOsVersion = \$osPair\.Container'
        $create | Should -Match 'osPairRelation = \$osPair\.Relation'
    }

    It 'exports Get-OsVersionPair from ImageHelpers' {
        $module | Should -Match "'Get-OsVersionPair'"
    }

    # N1 (home review of PR #28): the pin BOM must show when a thin baked on the
    # base layer's copy because the pull failed.
    It 'initialises genericPullOk to false before the refresh section' {
        $init    = $create.IndexOf('$genericPullOk = $false')
        $section = $create.IndexOf("Invoke-Section -Name 'Refresh generic BC image'")
        $init    | Should -BeGreaterThan 0
        $init    | Should -BeLessThan $section
    }

    It 'sets genericPullOk from the pull exit code, at script scope' {
        $refresh | Should -Match ([regex]::Escape('$script:genericPullOk = ($pullExit -eq 0)'))
        $refresh.IndexOf('$script:genericPullOk') | Should -BeGreaterThan $refresh.IndexOf('$pullExit = $LASTEXITCODE')
    }

    It 'records genericPullOk in the metadata' {
        $create | Should -Match 'genericPullOk = \[bool\]\$genericPullOk'
    }

    # Runs the real 'Refresh generic BC image' section in its own .ps1 file (so
    # $script: means what it means at build time) with docker stubbed.
    It 'genericPullOk is <Expected> when pull exit = <PullExit> and local copy = <HasCopy>' -ForEach @(
        @{ PullExit = 0; HasCopy = $true;  Expected = $true }
        @{ PullExit = 0; HasCopy = $false; Expected = $true }
        @{ PullExit = 1; HasCopy = $true;  Expected = $false }
    ) {
        $section = [regex]::Match($create, "(?s)function Invoke-Section \{.*?\r?\n\}").Value
        $refreshCall = [regex]::Match($create, "(?s)Invoke-Section -Name 'Refresh generic BC image' -Action \{.*?\r?\n\}").Value
        $copyLiteral = if ($HasCopy) { '$true' } else { '$false' }
        $stub = @"
`$genericImageName = '$floating'
function docker {
    if (`$args[0] -eq 'images') { if ($copyLiteral) { return '$floating' } else { return @() } }
    if (`$args[0] -eq 'pull') { `$global:LASTEXITCODE = $PullExit; return }
}
`$genericPullOk = `$false
$section
$refreshCall
[bool]`$genericPullOk
"@
        $path = Join-Path $TestDrive "refresh-$PullExit-$HasCopy.ps1"
        Set-Content -LiteralPath $path -Value $stub -Encoding ASCII
        $out = & $path 3>$null 6>$null
        $out | Select-Object -Last 1 | Should -Be $Expected
    }

    It 'still throws when the pull fails and there is no local copy' {
        $section = [regex]::Match($create, "(?s)function Invoke-Section \{.*?\r?\n\}").Value
        $refreshCall = [regex]::Match($create, "(?s)Invoke-Section -Name 'Refresh generic BC image' -Action \{.*?\r?\n\}").Value
        $stub = @"
`$genericImageName = '$floating'
function docker {
    if (`$args[0] -eq 'images') { return @() }
    if (`$args[0] -eq 'pull') { `$global:LASTEXITCODE = 1; return }
}
`$genericPullOk = `$false
$section
$refreshCall
"@
        $path = Join-Path $TestDrive 'refresh-nocopy.ps1'
        Set-Content -LiteralPath $path -Value $stub -Encoding ASCII
        { & $path 6>$null } | Should -Throw '*Failed to pull generic BC image*'
    }
}

Describe 'O1 stale-generic removal assumption (N2, home review of PR #28)' {
    It 'documents that removal relies on the base holding the old generic under the floating tag only' {
        $o1 = [regex]::Match($create, "(?s)# O1 \(2026-11-30\).*?Invoke-Section -Name 'Remove stale generic images'").Value
        $o1 | Should -Not -BeNullOrEmpty
        $o1 | Should -Match 'second tag'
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
