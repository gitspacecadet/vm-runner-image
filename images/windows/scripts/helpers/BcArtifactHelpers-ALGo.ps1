################################################################################
##  File:  BcArtifactHelpers-ALGo.ps1
##  Desc:  Validates an explicit BC artifact URL passed to the image build
##         (packer var bc_artifact_url -> env BC_ARTIFACT_URL), so a caller
##         such as the BC-freshness watcher can name the exact artifact to bake
##         instead of the build resolving "Latest" itself.
##         Also pins the generic BC image to its immutable <osversion>-<tag>
##         name (Get-PinnedGenericImageName, Set-BcContainerHelperConfigValue).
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

function Get-PinnedGenericImageName {
    <#
    .SYNOPSIS
        Returns the immutable <repository>:<osversion>-<tag> name of a generic BC
        image, or $null when its labels do not carry both versions.
    .DESCRIPTION
        Generic BC images carry 'osversion' and 'tag' labels, and MCR publishes
        each build under <osversion>-<tag> as well as under the floating
        ltsc20xx tag. New-BcImage rebuilds my: when the base's 'tag' label
        changes, so baking on the immutable name keeps my: reusable after
        Microsoft republishes the floating tag. Labels is the object from
        `docker inspect --format '{{json .Config.Labels}}'` | ConvertFrom-Json,
        or a hashtable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $ImageName,
        [AllowNull()] $Labels
    )

    if ($null -eq $Labels) { return $null }
    $values = @{}
    foreach ($name in 'osversion', 'tag') {
        $value = $null
        if ($Labels -is [System.Collections.IDictionary]) {
            if ($Labels.Contains($name)) { $value = $Labels[$name] }
        } elseif ($Labels.PSObject.Properties.Name -contains $name) {
            $value = $Labels.$name
        }
        if ("$value" -notmatch '^\d+\.\d+\.\d+\.\d+$') { return $null }
        $values[$name] = "$value"
    }
    # Strip only a trailing :tag; a registry port (host:5000/repo) has a '/' after it.
    $repository = $ImageName -replace ':[^:/]+$', ''
    return "${repository}:$($values['osversion'])-$($values['tag'])"
}

function Set-BcContainerHelperConfigValue {
    <#
    .SYNOPSIS
        Sets one key in a BcContainerHelper config JSON file and keeps the others.
    .DESCRIPTION
        BcContainerHelper loads C:\ProgramData\BcContainerHelper\BcContainerHelper.config.json
        first on every import (AL-Go's repo settings file is applied after it).
        Writes UTF-8 without BOM. Throws on an existing file that is not valid
        JSON rather than overwriting it: BcContainerHelper would fail to import
        with that file too.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Value
    )

    $config = [ordered]@{}
    if (Test-Path -LiteralPath $Path) {
        $raw = Get-Content -LiteralPath $Path -Raw
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $existing = $raw | ConvertFrom-Json -ErrorAction Stop
            foreach ($property in $existing.PSObject.Properties) { $config[$property.Name] = $property.Value }
        }
    }
    $config[$Name] = $Value

    $folder = Split-Path -Parent $Path
    if ($folder -and -not (Test-Path -LiteralPath $folder)) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
    }
    $json = ConvertTo-Json -InputObject ([pscustomobject]$config) -Depth 10
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}
