################################################################################
##  File:  Create-BcImage.ps1
##  Desc:  Pre-caches Business Central (BC) generic image, artifacts, and
##         pre-builds the Docker image so that future container creation on
##         the runner is much faster.
##
##  Behavior:
##   - Skips execution if BC_CACHE_SKIP=true environment variable is set
##   - Parameterizable via env vars:
##       BC_COUNTRY (default: us)
##       BC_TYPE (default: Sandbox)
##       BC_SELECT (default: Latest)
##       BC_ARTIFACT_URL (default: empty; when set, bakes exactly this artifact
##         and skips the BC_SELECT lookup; validated by Resolve-BcArtifactUrlInput)
##       BC_INCLUDE_TEST_TOOLKIT (default: true; bakes Test Runner/Framework/
##         Libraries into my: via New-BcImage -includeTestToolkit
##         -includeTestLibrariesOnly; not the full Microsoft test suite)
##       BC_CACHE_DIR (default: C:\bcartifacts.cache)
##   - Writes a metadata file to C:\bcartifacts.cache\bc-cache-metadata.json
##
##  What it does:
##   1. Pulls the current generic BC Docker image (always, so a thin build
##      picks up a newer generic than its base holds) and pins it to its
##      immutable <osversion>-<tag> name (also written to the BcContainerHelper
##      config); logs the host/container OS revision pair
##   2. Downloads BC artifacts and platform files to cache
##   3. Pre-builds a multitenant Docker image from the artifacts
##   4. Saves metadata for verification
##
##  This pre-built image reduces CI/CD build times from ~44 minutes to ~2-3 minutes
################################################################################
set-strictmode -version latest
$ErrorActionPreference = 'Stop'

if ($env:BC_CACHE_SKIP -and $env:BC_CACHE_SKIP.ToString().ToLower() -in @('1','true','yes','y')) {
	Write-Host "[BC CACHE] Skipping Business Central cache priming because BC_CACHE_SKIP=$($env:BC_CACHE_SKIP)"
	return
}

Write-Host "[BC CACHE] Starting Business Central cache priming" -ForegroundColor Cyan

function Invoke-Section {
	param(
		[Parameter(Mandatory)][string]$Name,
		[Parameter(Mandatory)][scriptblock]$Action
	)
	Write-Host "[BC CACHE] >>> $Name" -ForegroundColor Yellow
	& $Action
	Write-Host "[BC CACHE] <<< $Name" -ForegroundColor DarkYellow
}

Invoke-Section -Name 'Install BcContainerHelper' -Action {
	if (-not (Get-Module -ListAvailable -Name BcContainerHelper)) {
		Write-Host "Installing BcContainerHelper module"
		Install-Module -Name BcContainerHelper -Force -AllowClobber | Out-Null
	} else {
		Write-Host "BcContainerHelper already present"
	}
	Import-Module BcContainerHelper -Force
}

$hostOsVersion = (Get-CimInstance -ClassName Win32_OperatingSystem).Version
Write-Host "[BC CACHE] Host OS Version: $hostOsVersion"

$genericImageName = Get-BestGenericImageName -hostOsVersion $hostOsVersion
Write-Host "[BC CACHE] Generic image determined: $genericImageName"

# A' (operator 2026-12-03): always pull the floating generic. The base layer
# pulls it once a month (toolset docker.images), so skipping the pull when it is
# present made every thin build re-bake the base's generic: the pool ran the
# Oct 26 OOB generic (5773-1.0.2.138) while MCR had the Nov 10 security one
# (5870-1.0.2.140). When the base already holds the current generic, this pull
# is a seconds-long no-op. The old generic loses its tag and is removed by the
# 'Remove stale generic images' section below (O1), so the image does not grow.
# If the pull fails, bake on the base's copy with a warning; with no copy, fail.
# genericPullOk goes into the metadata, so the pin BOM shows a bake on the
# base's copy (pull failed) apart from a bake on a fresh pull.
$genericPullOk = $false
Invoke-Section -Name 'Refresh generic BC image' -Action {
	$existingImage = docker images --format "{{.Repository}}:{{.Tag}}" | Where-Object { $_ -eq $genericImageName }
	Write-Host "[BC CACHE] Pulling current generic: $genericImageName (local copy present: $([bool]$existingImage))"
	$pullTimer = [System.Diagnostics.Stopwatch]::StartNew()
	docker pull $genericImageName
	$pullExit = $LASTEXITCODE
	$script:genericPullOk = ($pullExit -eq 0)
	$pullTimer.Stop()
	if ($pullExit -eq 0) {
		Write-Host "[BC CACHE] Generic pull took $([int]$pullTimer.Elapsed.TotalSeconds) s"
	} elseif ($existingImage) {
		Write-Warning "[BC CACHE] docker pull $genericImageName failed (exit $pullExit); baking on the base layer's copy"
	} else {
		throw "Failed to pull generic BC image $genericImageName (exit $pullExit)"
	}
}

# Generic pin (2026-12-01). Get-BestGenericImageName returns a floating tag
# (ltsc2022) that Microsoft republishes every 1-3 weeks. New-BcImage rebuilds
# my: when the generic's 'tag' label differs from the one my: was built on, so
# after a republish every CI/CD job on a fresh VM rebuilt my: (tf e2e on pin
# 0045: baked 1.0.2.139, floating 1.0.2.140). Bake on the immutable
# <osversion>-<tag> name of the generic we hold, and write that name into the
# machine BcContainerHelper config (after the build) so AL-Go resolves the
# same base on the runner. If the pin fails, bake on the floating tag as before.
$floatingGenericImageName = $genericImageName
$bchConfigPath = 'C:\ProgramData\BcContainerHelper\BcContainerHelper.config.json'
Invoke-Section -Name 'Pin generic BC image' -Action {
	$labelsJson = docker inspect --format '{{json .Config.Labels}}' $floatingGenericImageName
	if ($LASTEXITCODE -ne 0) { throw "docker inspect $floatingGenericImageName failed (exit $LASTEXITCODE)" }
	$labels = ($labelsJson | Out-String) | ConvertFrom-Json
	$pinned = Get-PinnedGenericImageName -ImageName $floatingGenericImageName -Labels $labels
	if (-not $pinned) {
		Write-Warning "[BC CACHE] $floatingGenericImageName has no osversion/tag labels; baking on the floating tag (CI/CD may rebuild my: after a generic republish)"
		return
	}
	Write-Host "[BC CACHE] Pinning generic: $floatingGenericImageName -> $pinned"
	docker pull $pinned
	if ($LASTEXITCODE -ne 0) {
		Write-Warning "[BC CACHE] docker pull $pinned failed (exit $LASTEXITCODE); baking on the floating tag $floatingGenericImageName (CI/CD may rebuild my: after a generic republish)"
		return
	}
	$floatingId = docker image inspect --format '{{.Id}}' $floatingGenericImageName
	$pinnedId = docker image inspect --format '{{.Id}}' $pinned
	if ($floatingId -ne $pinnedId) {
		Write-Warning "[BC CACHE] $pinned ($pinnedId) is not the same image as $floatingGenericImageName ($floatingId); baking on the pinned name"
	}
	$script:genericImageName = $pinned
}
Write-Host "[BC CACHE] Generic image for the bake: $genericImageName"

# Host/container OS revision pair (operator 2026-12-03: no "container <= host"
# guard; make the pair visible in the log and the pin BOM instead). Process
# isolation needs only the same build (20348); the smoke container is the gate.
$hostUbr = $null
try { $hostUbr = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -Name UBR -ErrorAction Stop).UBR } catch { Write-Warning "[BC CACHE] Host UBR not readable: $($_.Exception.Message)" }
$hostOsFull = if ($null -ne $hostUbr) { "$hostOsVersion.$hostUbr" } else { "$hostOsVersion" }
$containerOsVersion = "$(docker image inspect --format '{{.OsVersion}}' $genericImageName)".Trim()
$osPair = Get-OsVersionPair -HostVersion $hostOsFull -ContainerVersion $containerOsVersion
Write-Host "[BC CACHE] OS pair: $($osPair.Line)"
if ($osPair.Relation -eq 'container-newer') {
	Write-Warning "[BC CACHE] Generic $containerOsVersion is newer than the host $hostOsFull; supported for Server 1809+, the smoke container under process isolation decides"
}

$country = if ($env:BC_COUNTRY) { $env:BC_COUNTRY } else { 'us' }
$type    = if ($env:BC_TYPE) { $env:BC_TYPE } else { 'Sandbox' }
$select  = if ($env:BC_SELECT) { $env:BC_SELECT } else { 'Latest' }
# Test toolkit bake (2026-11-30): default on. AL-Go's Import-TestToolkitToBcContainer
# skips apps that are already installed, which saves 84-93 s per job with tests.
$includeTestToolkit = -not ($env:BC_INCLUDE_TEST_TOOLKIT -and $env:BC_INCLUDE_TEST_TOOLKIT.ToString().ToLower() -in @('0','false','no','n'))
$cacheDir = if ($env:BC_CACHE_DIR) { $env:BC_CACHE_DIR } else { 'C:\bcartifacts.cache' }

New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
Write-Host "[BC CACHE] Using cache directory: $cacheDir"

Invoke-Section -Name 'Resolve artifact URL' -Action {
	# Explicit input (BC_ARTIFACT_URL, packer var bc_artifact_url) wins over the
	# build-time lookup, so the caller decides exactly what gets baked.
	$explicitUrl = Resolve-BcArtifactUrlInput -Url $env:BC_ARTIFACT_URL -Type $type -Country $country
	if ($explicitUrl) {
		$script:artifactUrl = $explicitUrl
		$script:artifactSource = 'explicit'
		Write-Host "[BC CACHE] Explicit artifact from BC_ARTIFACT_URL; Get-BCArtifactUrl lookup skipped"
	} else {
		$script:artifactUrl = Get-BCArtifactUrl -type $type -country $country -select $select
		$script:artifactSource = "select:$select"
	}
	if (-not $script:artifactUrl) { throw 'Artifact URL resolution returned empty result' }
	Write-Host "[BC CACHE] Artifact URL: $script:artifactUrl"
}

Invoke-Section -Name 'Download artifacts' -Action {
	Download-Artifacts -artifactUrl $script:artifactUrl -includePlatform -force -basePath $cacheDir
}

# Step 2: Build Docker Image
Invoke-Section -Name 'Build BC Docker Image' -Action {
	# Use "my" as imageName to match AL-Go convention
	$versionTag = ($script:artifactUrl -split '/')[-2]  # e.g., 27.0.38460.41755
	$imageName = "my"  # MUST match AL-Go default imageName parameter
	$imageTag = "$type-$versionTag-$country-mt"
	$script:fullImageName = "${imageName}:${imageTag}".ToLower()

	Write-Host "[BC CACHE] Building Docker image: $script:fullImageName"
	Write-Host "[BC CACHE] This image will be reused by AL-Go on every build"

	# Build the image using New-BcImage
	$buildParams = @{
		artifactUrl = $script:artifactUrl
		baseImage = $genericImageName
		imageName = $script:fullImageName
		isolation = 'process'
		multitenant = $true
		includeTestToolkit = $includeTestToolkit
		# Test Runner + Framework + Libraries only: what AL-Go installs (installTestRunner/
		# Framework/Libraries -> includeTestLibrariesOnly). Without it start.ps1 publishes the
		# whole Microsoft Tests-* suite (161 apps; Build BC Docker Image 36.0 min vs 14-21 before, verify build 46516282098).
		includeTestLibrariesOnly = $includeTestToolkit
	}
	Write-Host "[BC CACHE] Test toolkit baked into image: $includeTestToolkit (scope: $(if ($includeTestToolkit) { 'libraries' } else { 'none' }))"

	New-BcImage @buildParams

	Write-Host "[BC CACHE] Docker image built successfully"
	docker images $script:fullImageName
}

# After the build, so a failed bake leaves the config untouched. BcContainerHelper
# loads this file first on every import; a repo's AL-Go settings file is applied
# after it and wins only if it sets genericImageName itself.
Invoke-Section -Name 'Pin generic in BcContainerHelper config' -Action {
	if ($genericImageName -eq $floatingGenericImageName) {
		Write-Host "[BC CACHE] Generic not pinned; $bchConfigPath left unchanged"
		return
	}
	Set-BcContainerHelperConfigValue -Path $bchConfigPath -Name 'genericImageName' -Value $genericImageName
	Write-Host "[BC CACHE] genericImageName = $genericImageName in $bchConfigPath"
}

Invoke-Section -Name 'Write metadata' -Action {
	$metadata = [ordered]@{
		timestampUtc = (Get-Date).ToUniversalTime().ToString('o')
		hostOsVersion = $hostOsVersion
		hostOsVersionFull = $osPair.Host
		containerOsVersion = $osPair.Container
		osPairRelation = $osPair.Relation
		genericImage = $genericImageName
		genericImageFloating = $floatingGenericImageName
		genericPinned = ($genericImageName -ne $floatingGenericImageName)
		genericPullOk = [bool]$genericPullOk
		artifactUrl = $script:artifactUrl
		country = $country
		type = $type
		select = $select
		includeTestToolkit = $includeTestToolkit
		testToolkitScope = $(if ($includeTestToolkit) { 'libraries' } else { 'none' })
		artifactSource = $script:artifactSource
		cacheDir = $cacheDir
		dockerImage = $script:fullImageName
	}
	$metadataPath = Join-Path $cacheDir 'bc-cache-metadata.json'
	$metadata | ConvertTo-Json -Depth 5 | Out-File -FilePath $metadataPath -Encoding UTF8
	Write-Host "[BC CACHE] Metadata written: $metadataPath"
}

# O1 (2026-11-30): New-BcImage pulls the latest generic tag. When Microsoft
# refreshed it after the base layer was built, the old generic stays in the
# image as mcr.microsoft.com/businesscentral:<none> (it keeps a digest
# reference, so it is not "dangling" and docker image prune skips it). AL-Go's
# Flush-ContainerHelperCache then deletes it on the first job of every fresh
# VM: 186-214 s measured on image 1.20261130.1514. Remove it here instead.
# Assumes the base holds the old generic under the floating tag only: if a base
# ever adds a second tag to it, it is not <none>, is kept here and grows the image.
Invoke-Section -Name 'Remove stale generic images' -Action {
	$genericRepo = ($genericImageName -split ':')[0]
	$stale = @(docker images $genericRepo --format '{{.ID}} {{.Tag}}' | Where-Object { ($_ -split ' ')[1] -eq '<none>' } | ForEach-Object { ($_ -split ' ')[0] } | Select-Object -Unique)
	if ($stale.Count -eq 0) {
		Write-Host "[BC CACHE] No stale generic images in $genericRepo"
	}
	foreach ($id in $stale) {
		Write-Host "[BC CACHE] Removing stale generic image $genericRepo@$id"
		docker rmi $id
		if ($LASTEXITCODE -ne 0) { Write-Warning "[BC CACHE] docker rmi $id failed (exit $LASTEXITCODE); BcCache.Tests will report it" }
	}
	docker image prune --force | Out-Host
	docker images $genericRepo | Out-Host
}

Write-Host "[BC CACHE] Completed Business Central cache priming" -ForegroundColor Green
