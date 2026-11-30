################################################################################
##  File:  BcArtifactHelpers-ALGo.ps1
##  Desc:  Validates an explicit BC artifact URL passed to the image build
##         (packer var bc_artifact_url -> env BC_ARTIFACT_URL), so a caller
##         such as the BC-freshness watcher can name the exact artifact to bake
##         instead of the build resolving "Latest" itself.
################################################################################

function Resolve-BcArtifactUrlInput {
    <#
    .SYNOPSIS
        Returns the normalized explicit BC artifact URL, or $null when none is given.
    .DESCRIPTION
        Accepts only https://bcartifacts*.<azurefd.net|azureedge.net|blob.core.windows.net>/<type>/<a.b.c.d>/<country>
        with no query string, where <type> and <country> match the build's
        BC_TYPE and BC_COUNTRY (case-insensitive). Anything else throws, so a
        wrong input fails the build instead of baking an unexpected artifact.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][AllowNull()][string] $Url,
        [Parameter(Mandatory)][string] $Type,
        [Parameter(Mandatory)][string] $Country
    )

    if ([string]::IsNullOrWhiteSpace($Url)) { return $null }

    $normalized = $Url.Trim().TrimEnd('/')
    $pattern = '^https://bcartifacts[a-z0-9-]*(\.[a-z0-9-]+)*\.(azurefd\.net|azureedge\.net|blob\.core\.windows\.net)/(?<type>[A-Za-z]+)/(?<version>\d+\.\d+\.\d+\.\d+)/(?<country>[A-Za-z0-9]+)$'
    $match = [regex]::Match($normalized, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $match.Success) {
        throw "BC_ARTIFACT_URL '$Url' is not a bcartifacts URL of the form https://bcartifacts.../<type>/<a.b.c.d>/<country>"
    }
    if ($match.Groups['type'].Value -ne $Type) {
        throw "BC_ARTIFACT_URL type '$($match.Groups['type'].Value)' does not match BC_TYPE '$Type'"
    }
    if ($match.Groups['country'].Value -ne $Country) {
        throw "BC_ARTIFACT_URL country '$($match.Groups['country'].Value)' does not match BC_COUNTRY '$Country'"
    }
    return $normalized
}
