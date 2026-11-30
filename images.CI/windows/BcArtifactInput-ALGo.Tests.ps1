################################################################################
##  File:  BcArtifactInput-ALGo.Tests.ps1
##  Desc:  Offline checks for the explicit BC artifact input (bc_artifact_url):
##         - Resolve-BcArtifactUrlInput accepts only bcartifacts URLs whose
##           type/country match the build, and returns $null when unset;
##         - both ALGo builds pass BC_ARTIFACT_URL to Create-BcImage;
##         - Create-BcImage skips the Latest lookup only when the input is set.
##  Run:   Invoke-Pester images.CI/windows
################################################################################

BeforeAll {
    $repoRoot    = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $templateDir = Join-Path $repoRoot 'images\windows\templates'
    $helperPath  = Join-Path $repoRoot 'images\windows\scripts\helpers\BcArtifactHelpers-ALGo.ps1'
    $createPath  = Join-Path $repoRoot 'images\windows\scripts\build\Create-BcImage.ps1'
    . $helperPath
    $good = 'https://bcartifacts-exdbf9fwegejdqak.b02.azurefd.net/sandbox/29.1.57326.59168/us'
}

Describe 'Resolve-BcArtifactUrlInput' {
    It 'returns $null for an empty or missing input' {
        Resolve-BcArtifactUrlInput -Url '' -Type 'Sandbox' -Country 'us' | Should -BeNullOrEmpty
        Resolve-BcArtifactUrlInput -Url $null -Type 'Sandbox' -Country 'us' | Should -BeNullOrEmpty
        Resolve-BcArtifactUrlInput -Url '   ' -Type 'Sandbox' -Country 'us' | Should -BeNullOrEmpty
    }

    It 'accepts the public sandbox index URL shape, case-insensitive on type' {
        Resolve-BcArtifactUrlInput -Url $good -Type 'Sandbox' -Country 'us' | Should -Be $good
    }

    It 'trims whitespace and a trailing slash so the version split still works' {
        $r = Resolve-BcArtifactUrlInput -Url " $good/ " -Type 'Sandbox' -Country 'us'
        $r | Should -Be $good
        ($r -split '/')[-2] | Should -Be '29.1.57326.59168'
    }

    It 'accepts the blob and azureedge bcartifacts hosts' {
        Resolve-BcArtifactUrlInput -Url 'https://bcartifacts.blob.core.windows.net/sandbox/29.1.57326.59168/us' -Type 'Sandbox' -Country 'us' | Should -Not -BeNullOrEmpty
        Resolve-BcArtifactUrlInput -Url 'https://bcartifacts.azureedge.net/sandbox/29.1.57326.59168/us' -Type 'Sandbox' -Country 'us' | Should -Not -BeNullOrEmpty
    }

    It 'rejects <Case>' -ForEach @(
        @{ Case = 'http';               Url = 'http://bcartifacts-exdbf9fwegejdqak.b02.azurefd.net/sandbox/29.1.57326.59168/us' }
        @{ Case = 'a foreign host';     Url = 'https://evil.example.net/sandbox/29.1.57326.59168/us' }
        @{ Case = 'a lookalike host';   Url = 'https://bcartifacts.azurefd.net.evil.example/sandbox/29.1.57326.59168/us' }
        @{ Case = 'a prefix-named storage account'; Url = 'https://bcartifactsevil.blob.core.windows.net/sandbox/29.1.57326.59168/us' }
        @{ Case = 'a prefix-named front door';      Url = 'https://bcartifacts-attacker.b02.azurefd.net/sandbox/29.1.57326.59168/us' }
        @{ Case = 'a user-info trick';  Url = 'https://bcartifacts.blob.core.windows.net@evil.example/sandbox/29.1.57326.59168/us' }
        @{ Case = 'an explicit port';   Url = 'https://bcartifacts.blob.core.windows.net:8443/sandbox/29.1.57326.59168/us' }
        @{ Case = 'a fragment';         Url = "$good#x" }
        @{ Case = 'a query string';     Url = "$good`?sv=2020" }
        @{ Case = 'a short version';    Url = 'https://bcartifacts-exdbf9fwegejdqak.b02.azurefd.net/sandbox/29.1/us' }
        @{ Case = 'a missing country';  Url = 'https://bcartifacts-exdbf9fwegejdqak.b02.azurefd.net/sandbox/29.1.57326.59168' }
        @{ Case = 'the index file';     Url = 'https://bcartifacts-exdbf9fwegejdqak.b02.azurefd.net/sandbox/indexes/us.json' }
    ) {
        { Resolve-BcArtifactUrlInput -Url $Url -Type 'Sandbox' -Country 'us' } | Should -Throw
    }

    It 'rejects a type or country that differs from the build' {
        { Resolve-BcArtifactUrlInput -Url $good -Type 'OnPrem' -Country 'us' } | Should -Throw '*does not match BC_TYPE*'
        { Resolve-BcArtifactUrlInput -Url $good -Type 'Sandbox' -Country 'de' } | Should -Throw '*does not match BC_COUNTRY*'
    }
}

Describe 'bc_artifact_url wiring' {
    It 'declares bc_artifact_url with an empty default' {
        $v = Get-Content -LiteralPath (Join-Path $templateDir 'variable.windows-algo.pkr.hcl') -Raw
        $v | Should -Match '(?s)variable "bc_artifact_url" \{\s*type\s*=\s*string\s*default\s*=\s*""'
    }

    It 'passes BC_ARTIFACT_URL to Create-BcImage in <Name>' -ForEach @(
        @{ Name = 'build.windows-2022-algo.pkr.hcl' }
        @{ Name = 'build.windows-2022-algo-bc.pkr.hcl' }
    ) {
        $t = Get-Content -LiteralPath (Join-Path $templateDir $Name) -Raw
        $t | Should -Match '(?s)"BC_ARTIFACT_URL=\$\{var\.bc_artifact_url\}",[^\]]*\]\s*scripts\s*=\s*\[\s*"\$\{path\.root\}/\.\./scripts/build/Create-BcImage\.ps1"'
    }

    It 'Create-BcImage validates the input and only then skips the lookup' {
        $c = Get-Content -LiteralPath $createPath -Raw
        $c | Should -Match 'Resolve-BcArtifactUrlInput -Url \$env:BC_ARTIFACT_URL -Type \$type -Country \$country'
        $c | Should -Match '(?s)if \(\$explicitUrl\) \{.*\} else \{\s*\$script:artifactUrl = Get-BCArtifactUrl -type \$type -country \$country -select \$select'
    }

    It 'exports Resolve-BcArtifactUrlInput from ImageHelpers' {
        $m = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\helpers\ImageHelpers.psm1') -Raw
        $m | Should -Match '(?s)\. \$PSScriptRoot\\BcArtifactHelpers-ALGo\.ps1\s*Export-ModuleMember -Function @\(\s*''Resolve-BcArtifactUrlInput'''
    }
}
