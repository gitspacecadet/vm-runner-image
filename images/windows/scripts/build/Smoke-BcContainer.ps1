################################################################################
##  File:  Smoke-BcContainer.ps1
##  Desc:  Validates the pre-built BC docker image actually starts a container.
##         Companion to Create-BcImage.ps1: that script builds + tags the image;
##         this script spins up a real container from it, verifies service tier
##         reachability, then tears down. Catches "image built but doesn't run"
##         bugs at bake time rather than in customer CI/CD.
##
##  Behavior:
##   - Skips if BC_CACHE_SKIP=true (same gate as Create-BcImage.ps1)
##   - Reads bc-cache-metadata.json for the image name
##   - Creates a container (name: bcsmoke) with a random per-image credential,
##     waits up to 6 min for service tier reachability, then KEEPS it by default
##     (keep-container experiment; BC_SMOKE_REMOVE=true removes it)
##   - Fails the Packer build if container won't start (treats image as broken)
##
##  Trade-off (project-owner-approved 2026-06-08 as Option A -- smoke-test only):
##   - Adds ~3-5 min to Packer wall-clock
##   - No CI/CD reuse benefit (container state isn't snapshotted; would be
##     hostname/license-bound on the Packer VM)
##   - Reliability win: a broken BC image fails the bake, not the customer build
################################################################################
set-strictmode -version latest
$ErrorActionPreference = 'Stop'

# Slim-build F3 (2026-12-03): the image tests that do not touch docker run while
# the smoke container starts (smoke ~4.0 min, tests ~2.5 min on run 46855662340).
# BC_SMOKE_PARALLEL_TESTS = comma list for RunAll-ALGo-Tests.ps1 -Tests;
# BC_SMOKE_TESTS_OUTPUT = its NUnit file. Unset = no parallel tests (as before).
# A child process of this provisioner, not a scheduled task: WinRM ends child
# processes with the provisioner's shell, so it must finish inside this script,
# and it runs as the same user as the serial tests.
function Start-ParallelTests {
	$names = $env:BC_SMOKE_PARALLEL_TESTS
	if (-not $names) { return $null }
	$runAll = 'C:\image\tests\RunAll-ALGo-Tests.ps1'
	$output = if ($env:BC_SMOKE_TESTS_OUTPUT) { $env:BC_SMOKE_TESTS_OUTPUT } else { 'C:\image\tests\testResults-parallel.xml' }
	$log = 'C:\image\tests\parallel-tests.out.log'
	$err = 'C:\image\tests\parallel-tests.err.log'
	Write-Host "[BC SMOKE] Starting image tests in parallel: $names"
	$argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$runAll`"", '-Tests', "`"$names`"", '-OutputPath', "`"$output`"")
	$p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -RedirectStandardOutput $log -RedirectStandardError $err -NoNewWindow -PassThru
	# PS 5.1: read Handle now, or ExitCode stays empty after the process exits.
	$null = $p.Handle
	return [pscustomobject]@{ Process = $p; Log = $log; Err = $err; Names = $names; Start = (Get-Date) }
}

function Complete-ParallelTests {
	param($Run, [int] $TimeoutMinutes = 20)
	if (-not $Run) { return }
	$timedOut = -not $Run.Process.WaitForExit($TimeoutMinutes * 60 * 1000)
	if ($timedOut) { try { $Run.Process.Kill() } catch { Write-Warning "[BC SMOKE] Could not stop the test process: $_" } }
	foreach ($f in @($Run.Log, $Run.Err)) {
		if (Test-Path -LiteralPath $f) {
			Get-Content -LiteralPath $f | ForEach-Object { Write-Host "[TESTS] $_" }
			Remove-Item -LiteralPath $f -Force
		}
	}
	$secs = [Math]::Round(((Get-Date) - $Run.Start).TotalSeconds, 1)
	if ($timedOut) { throw "[BC SMOKE] Parallel image tests failed: still running after $TimeoutMinutes min ($($Run.Names))" }
	$code = $Run.Process.ExitCode
	Write-Host "[BC SMOKE] Parallel image tests finished in ${secs}s with exit code $code"
	if ($code -ne 0) { throw "[BC SMOKE] Parallel image tests failed (exit $code): $($Run.Names)" }
}

if ($env:BC_CACHE_SKIP -and $env:BC_CACHE_SKIP.ToString().ToLower() -in @('1','true','yes','y')) {
	Write-Host "[BC SMOKE] Skipping Business Central smoke-test because BC_CACHE_SKIP=$($env:BC_CACHE_SKIP)"
	# No smoke to overlap with: still run the requested tests, one after the other.
	Complete-ParallelTests -Run (Start-ParallelTests)
	return
}

Write-Host "[BC SMOKE] Starting Business Central container smoke-test" -ForegroundColor Cyan

$cacheDir = if ($env:BC_CACHE_DIR) { $env:BC_CACHE_DIR } else { 'C:\bcartifacts.cache' }
$metadataPath = Join-Path $cacheDir 'bc-cache-metadata.json'
if (-not (Test-Path $metadataPath)) {
	throw "[BC SMOKE] Cache metadata missing at $metadataPath -- Create-BcImage.ps1 must have failed or been skipped"
}

$metadata = Get-Content $metadataPath -Raw | ConvertFrom-Json
$imageName = $metadata.dockerImage
$artifactUrl = $metadata.artifactUrl
if (-not $imageName) { throw "[BC SMOKE] bc-cache-metadata.json missing dockerImage field" }
Write-Host "[BC SMOKE] Target image: $imageName"
Write-Host "[BC SMOKE] Artifact URL: $artifactUrl"

Import-Module BcContainerHelper -Force

$containerName = 'bcsmoke'
$cleanupRequired = $false

# Per-image random credential (operator ruling 2026-11-18, item 5c). It replaces
# the old fixed 'admin' password, which every runner carried because the smoke
# container is kept (see the finally block).
#   - Generated here, held only in memory, never written to disk or the log.
#   - BcContainerHelper hands it to the container AES-encrypted with a one-time
#     key that both the host and the container delete, so it can't be recovered.
#   - Nothing needs it later: the checks below don't authenticate, the container
#     restarts without it, and CI/CD jobs create their own containers.
function New-SmokePassword {
	$bytes = New-Object Byte[] 15
	$rng = [System.Security.Cryptography.RNGCryptoServiceProvider]::Create()
	try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
	# 15 bytes -> exactly 20 base64 chars (no '=' padding). '+' and '/' map to
	# letters so the value is safe in any quoting. The fixed 'Aa1!' tail
	# guarantees the upper/lower/digit/symbol classes BC and SQL require.
	$core = [Convert]::ToBase64String($bytes).Replace('+', 'k').Replace('/', 'q')
	return ConvertTo-SecureString -String ($core + 'Aa1!') -AsPlainText -Force
}
$smokeCredential = New-Object System.Management.Automation.PSCredential('admin', (New-SmokePassword))

$parallelRun = Start-ParallelTests

try {
	Write-Host "[BC SMOKE] Creating container '$containerName' from $imageName"
	$createStart = Get-Date

	$newContainerParams = @{
		containerName      = $containerName
		imageName          = $imageName
		artifactUrl        = $artifactUrl
		auth               = 'NavUserPassword'
		Credential         = $smokeCredential
		updateHosts        = $true
		accept_eula        = $true
		accept_outdated    = $true
		multitenant        = $true
		isolation          = 'process'
		shortcuts          = 'None'
		includeTestToolkit = $false
		doNotExportObjectsToText = $true
	}

	# Reuse guard (2026-12-01): New-BcContainer runs the same reuse check AL-Go
	# does (New-BcImage compares my: with the generic BcContainerHelper resolves
	# now). If it rebuilt my:, CI/CD would rebuild it too and the bake is wasted.
	$imageIdBefore = docker image inspect --format '{{.Id}}' $imageName
	$cleanupRequired = $true
	New-BcContainer @newContainerParams
	$imageIdAfter = docker image inspect --format '{{.Id}}' $imageName
	if ($imageIdAfter -ne $imageIdBefore) {
		throw "[BC SMOKE] New-BcContainer rebuilt $imageName ($imageIdBefore -> $imageIdAfter): the baked image is not reused. Check the 'Image ... should be' line above and genericImageName in C:\ProgramData\BcContainerHelper\BcContainerHelper.config.json"
	}
	Write-Host "[BC SMOKE] Baked image reused: $imageName ($imageIdAfter)"

	$createElapsed = (Get-Date) - $createStart
	Write-Host "[BC SMOKE] Container created in $([Math]::Round($createElapsed.TotalSeconds,1))s"

	# Service-tier check (item 5d). The old loop called Test-BcContainer with a
	# non-existent -doNotCheckHealth switch (silently dropped: it is not an
	# advanced function) and ignored its result, so it always passed at once.
	# Now three real checks, each cheap; a ready container passes on the first
	# pass (a few seconds, the docker exec), so the 2-min budget is only spent
	# when something is actually wrong:
	#   1. the container is running (docker inspect, free)
	#   2. its Docker health is not 'unhealthy' (docker inspect, free)
	#   3. the BC service tier Windows service is Running inside it (docker exec)
	$reachable = $false
	$lastProblem = 'not checked yet'
	$deadline = (Get-Date).AddMinutes(2)
	# PS 5.1: under 'Stop', a docker stderr line merged by 2>&1 becomes a
	# terminating NativeCommandError. Judge by exit code/output instead.
	$savedEap = $ErrorActionPreference
	$ErrorActionPreference = 'Continue'
	while ((Get-Date) -lt $deadline) {
		$state = (docker inspect -f '{{.State.Running}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' $containerName 2>&1 | Out-String).Trim()
		$running, $health = $state -split '\|', 2
		if ($LASTEXITCODE -ne 0 -or $running -ne 'true') {
			$lastProblem = "container not running (docker inspect: $state)"
		} elseif ($health -eq 'unhealthy') {
			$lastProblem = 'container health is unhealthy'
		} else {
			$nst = (docker exec $containerName powershell -NoProfile -Command "(Get-Service -Name 'MicrosoftDynamicsNavServer*' | Where-Object Status -eq 'Running' | Measure-Object).Count" 2>&1 | Out-String).Trim()
			if ($LASTEXITCODE -eq 0 -and $nst -match '^[1-9]\d*$') {
				Write-Host "[BC SMOKE] Container running (health: $health); $nst BC service tier service(s) Running"
				$reachable = $true
				break
			}
			$lastProblem = "BC service tier not Running inside the container (docker exec rc=$LASTEXITCODE, output: $nst)"
		}
		Start-Sleep -Seconds 5
	}
	$ErrorActionPreference = $savedEap

	if (-not $reachable) {
		throw "[BC SMOKE] Service tier check failed inside the 2-min window after container start: $lastProblem"
	}

	Write-Host "[BC SMOKE] Service tier reachable. Verifying basic container info..."
	$containerInfo = Get-BcContainerArtifactUrl -containerName $containerName
	if (-not $containerInfo) {
		throw "[BC SMOKE] Get-BcContainerArtifactUrl returned empty -- container metadata not accessible"
	}
	Write-Host "[BC SMOKE] Container artifact URL: $containerInfo"

	# Test toolkit bake (2026-11-30): when Create-BcImage baked the toolkit, the
	# apps AL-Go's Import-TestToolkit looks for must already be installed in the
	# image's default tenant; otherwise every job pays the 84-93 s import again.
	if ($metadata.PSObject.Properties['includeTestToolkit'] -and $metadata.includeTestToolkit) {
		$installed = @(Get-BcContainerAppInfo -containerName $containerName -tenant default -tenantSpecificProperties | Where-Object { $_.IsInstalled } | ForEach-Object { $_.Name })
		foreach ($app in @('Test Runner', 'Any', 'Library Assert')) {
			if ($installed -notcontains $app) {
				throw "[BC SMOKE] Test toolkit app '$app' is not installed in $imageName (installed: $($installed.Count) apps)"
			}
		}
		Write-Host "[BC SMOKE] Test toolkit baked: Test Runner, Any, Library Assert installed ($($installed.Count) installed apps)"
	}
	Write-Host "[BC SMOKE] Container is healthy. Smoke-test passed." -ForegroundColor Green
}
finally {
	if ($cleanupRequired) {
		# EXPERIMENT 2026-06-09: Keep the smoke container in the image (skip Remove-BcContainer)
		# to test whether a pre-baked BC container shortens cold-VM container creation time on
		# the subsequent CI/CD run that uses the new image. New-BcContainer in the CI/CD uses
		# a different container name (bc<workflowRunId>), so this container sits as a "decoy"
		# warming Docker layer cache + OS file cache + possibly the BC service tier in RAM
		# (because --restart unless-stopped will auto-start it on VM boot).
		#
		# Default is "keep". To revert to normal smoke-then-remove behavior, set
		# BC_SMOKE_REMOVE=true in the Packer environment_vars.
		$shouldRemove = $env:BC_SMOKE_REMOVE -and $env:BC_SMOKE_REMOVE.ToString().ToLower() -in @('1','true','yes','y')
		if ($shouldRemove) {
			Write-Host "[BC SMOKE] Removing smoke container '$containerName' (BC_SMOKE_REMOVE=true)..."
			try {
				Remove-BcContainer -containerName $containerName
				Write-Host "[BC SMOKE] Smoke container removed."
			} catch {
				Write-Warning "[BC SMOKE] Failed to remove container '$containerName': $_"
			}
		} else {
			Write-Host "[BC SMOKE] EXPERIMENT: keeping container '$containerName' in image (BC_SMOKE_REMOVE not set)."
			Write-Host "[BC SMOKE]   --restart unless-stopped means container auto-restarts on VM boot."
			Write-Host "[BC SMOKE]   On the next CI/CD using this image, observe whether container creation time"
			Write-Host "[BC SMOKE]   drops from ~360s (cold-VM) toward ~126s (warm-runner) baseline."

			# Write durable marker so CSE on the VMSS instance can declare keep-container=true
			# in the [PROBE_KEEP_CONTAINER] log line ScaleIn's harvester correlates against image versions.
			$markerPath = Join-Path $cacheDir 'keep-container-marker.json'
			try {
				$marker = [ordered]@{
					enabled       = $true
					containerName = $containerName
					imageName     = $imageName
					bakedAtUtc    = (Get-Date).ToUniversalTime().ToString('o')
					commit        = 'cb27d8f5'  # experiment commit; bumps with future revisions
				}
				$marker | ConvertTo-Json -Depth 5 | Out-File -FilePath $markerPath -Encoding UTF8
				Write-Host "[BC SMOKE]   Marker written: $markerPath"
			} catch {
				Write-Warning "[BC SMOKE]   Failed to write keep-container marker: $_"
			}
		}
	}
}

# Only reached when the smoke passed; a failed smoke already fails the build.
Complete-ParallelTests -Run $parallelRun

Write-Host "[BC SMOKE] Completed Business Central container smoke-test" -ForegroundColor Green
