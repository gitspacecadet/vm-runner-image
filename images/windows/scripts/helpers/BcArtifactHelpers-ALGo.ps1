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
        Accepts only https://<allowed host>/<type>/<a.b.c.d>/<country> with no
        query, fragment, user info or port, on an exact host allowlist, where <type> and <country> match the build's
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
    # Exact host allowlist: a prefix match would accept any storage account or
    # CDN endpoint someone else names "bcartifacts...".
    $allowedHosts = @(
        'bcartifacts-exdbf9fwegejdqak.b02.azurefd.net'
        'bcartifacts.blob.core.windows.net'
        'bcartifacts.azureedge.net'
    )
    $uri = $null
    if (-not [Uri]::TryCreate($normalized, [UriKind]::Absolute, [ref] $uri) -or $uri.Scheme -ne 'https' -or
        $uri.Query -or $uri.Fragment -or $uri.UserInfo -or -not $uri.IsDefaultPort -or
        ($allowedHosts -notcontains $uri.Host.ToLowerInvariant())) {
        throw "BC_ARTIFACT_URL '$Url' is not an https URL on an allowed BC artifacts host ($($allowedHosts -join ', '))"
    }
    $match = [regex]::Match($uri.AbsolutePath, '^/(?<type>[A-Za-z]+)/(?<version>\d+\.\d+\.\d+\.\d+)/(?<country>[A-Za-z0-9]+)$')
    if (-not $match.Success) {
        throw "BC_ARTIFACT_URL '$Url' path is not /<type>/<a.b.c.d>/<country>"
    }
    if ($match.Groups['type'].Value -ne $Type) {
        throw "BC_ARTIFACT_URL type '$($match.Groups['type'].Value)' does not match BC_TYPE '$Type'"
    }
    if ($match.Groups['country'].Value -ne $Country) {
        throw "BC_ARTIFACT_URL country '$($match.Groups['country'].Value)' does not match BC_COUNTRY '$Country'"
    }
    return $normalized
}
