################################################################################
##  File:  StaleGenericPrune-ALGo.Tests.ps1
##  Desc:  Offline checks for speed fix O1: Create-BcImage removes untagged
##         (stale) mcr.microsoft.com/businesscentral images after the my:
##         bake, and BcCache.Tests (in-image) asserts none is left.
##         Measured cause: image 1.20261130.1514 shipped the pre-refresh
##         generic as businesscentral:<none>; AL-Go's first job on every
##         fresh VM spent 186-214 s deleting it.
##  Run:   Invoke-Pester images.CI/windows
################################################################################

BeforeAll {
    $repoRoot   = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $create     = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\build\Create-BcImage.ps1') -Raw
    $bcTests    = Get-Content -LiteralPath (Join-Path $repoRoot 'images\windows\scripts\tests\BcCache.Tests.ps1') -Raw
}

Describe 'O1 stale generic image removal' {
    It 'runs after the my: image is built and the metadata is written' {
        $build   = $create.IndexOf("Invoke-Section -Name 'Build BC Docker Image'")
        $meta    = $create.IndexOf("Invoke-Section -Name 'Write metadata'")
        $prune   = $create.IndexOf("Invoke-Section -Name 'Remove stale generic images'")
        $done    = $create.IndexOf('Completed Business Central cache priming')
        $prune | Should -BeGreaterThan $build
        $prune | Should -BeGreaterThan $meta
        $done  | Should -BeGreaterThan $prune
    }

    It 'removes only untagged images of the generic repository, by id' {
        $create | Should -Match "\`$genericRepo = \(\`$genericImageName -split ':'\)\[0\]"
        $create | Should -Match "docker images \`$genericRepo --format '\{\{\.ID\}\} \{\{\.Tag\}\}' \| Where-Object \{ \(\`$_ -split ' '\)\[1\] -eq '<none>' \}"
        $create | Should -Match 'docker rmi \$id'
        $create | Should -Not -Match 'docker rmi[^\r\n]*\$genericImageName'
        $create | Should -Not -Match 'docker (system|image) prune[^\r\n]*(-a|--all)'
    }

    It 'BcCache.Tests asserts no untagged generic image is left, skipped on the base layer' {
        $bcTests | Should -Match '(?s)It "No stale \(untagged\) generic BC image is left" -Skip:\$bcCacheSkip \{.*docker images mcr\.microsoft\.com/businesscentral --format "\{\{\.Tag\}\}".*Should -Not -Contain ''<none>'''
    }
}
