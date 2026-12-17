[CmdletBinding()]
param(
    [switch]$UpdateThirdParty,
    [switch]$UpgradeThirdParty,
    [switch]$SkipThirdParty,
    [switch]$SkipPythonEnv,
    [switch]$IncludeWorkBuddy,
    [switch]$SkipAntigravity,
    [switch]$Force
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$skillsDir = Join-Path $repoRoot "skills"
if (-not (Test-Path -LiteralPath $skillsDir -PathType Container)) {
    throw "Skills directory not found: $skillsDir"
}
$skillsSrc = (Resolve-Path -LiteralPath $skillsDir).Path
$thirdPartyRoot = Join-Path $repoRoot "third-party"
$vendorRoot = Join-Path $repoRoot "vendor"
$lintScript = Join-Path $PSScriptRoot "lint_skills.py"
$backupBase = Join-Path $env:USERPROFILE ".agent-skills-backup"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$overrideBegin = "<!-- agent-skills:overrides:begin -->"
$overrideEnd = "<!-- agent-skills:overrides:end -->"

if ($UpgradeThirdParty -and $SkipThirdParty) {
    throw "-UpgradeThirdParty cannot be combined with -SkipThirdParty."
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

# Runs a native command without letting Windows PowerShell 5.1 turn stderr
# output (e.g. git progress lines) into terminating errors. Fails on a
# non-zero exit code and includes the captured output in the error.
function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)][string]$What,
        [Parameter(Mandatory = $true)][scriptblock]$Command
    )
    $__inPrev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $global:LASTEXITCODE = 0
    try {
        $__inOut = @(& $Command 2>&1 | ForEach-Object { "$_" })
        $__inCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $__inPrev
    }
    if ($__inCode -ne 0) {
        throw "$What failed (exit $__inCode):`n$($__inOut -join "`n")"
    }
    return $__inOut
}

function Get-ItemSafe {
    param([string]$Path)
    try {
        return Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    } catch {
        return $null
    }
}

function Write-Utf8File {
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, $utf8NoBom)
}

function Get-GitHubSlug {
    param([string]$Url)
    if ($Url -match '^https?://github\.com/([^/]+)/([^/]+?)(?:\.git)?/?$') {
        return @{ Owner = $Matches[1]; Repo = $Matches[2] }
    }
    return $null
}

function Resolve-LatestRelease {
    param([string]$UpstreamUrl)
    $slug = Get-GitHubSlug -Url $UpstreamUrl
    if ($slug) {
        try {
            $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$($slug.Owner)/$($slug.Repo)/releases/latest" `
                -Headers @{ "User-Agent" = "agent-skills-setup" } -TimeoutSec 15
            if ($rel.tag_name) {
                return [string]$rel.tag_name
            }
        } catch {
            Write-Warning "GitHub releases API unavailable ($($_.Exception.Message)); falling back to the highest version tag."
        }
    }
    $tagLines = Invoke-Native -What "git ls-remote --tags $UpstreamUrl" -Command {
        git ls-remote --tags --refs --sort=-v:refname $UpstreamUrl
    }
    foreach ($line in $tagLines) {
        if ($line -match 'refs/tags/(v?\d+(?:\.\d+)*)$') {
            return $Matches[1]
        }
    }
    throw "Cannot resolve a release or version tag for $UpstreamUrl. Pin 'version' and 'commit' in source.json manually."
}

function Read-SourceRef {
    param([string]$SkillDir)
    $refFile = Join-Path $SkillDir ".source-ref"
    if (-not (Test-Path -LiteralPath $refFile)) { return $null }
    $parts = @(([System.IO.File]::ReadAllText($refFile)).Split("`n") | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($parts.Count -lt 2) { return $null }
    return @{ Ref = $parts[0]; Commit = $parts[1] }
}

# Clones $Ref of the upstream into a temp dir, copies the payload to $StageDir
# and returns the checked-out commit SHA.
function Get-ThirdPartyPayload {
    param(
        [object]$Spec,
        [string]$Ref,
        [string]$StageDir
    )
    $url = [string]$Spec.upstream
    $subdir = [string]$Spec.subdir
    $tmpDir = Join-Path $env:TEMP ("agent-skills-fetch-" + $Spec.name + "-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    Write-Host "  [fetch] $($Spec.name) @ $Ref from $url..."
    try {
        if ($subdir) {
            Invoke-Native -What "git clone $url@$Ref" -Command {
                git clone --quiet --depth 1 --filter=blob:none --sparse --branch $Ref $url $tmpDir
            } | Out-Null
            Invoke-Native -What "git sparse-checkout set $subdir" -Command {
                git -C $tmpDir sparse-checkout set $subdir
            } | Out-Null
            $payloadDir = Join-Path $tmpDir ($subdir -replace '/', '\')
        } else {
            Invoke-Native -What "git clone $url@$Ref" -Command {
                git clone --quiet --depth 1 --branch $Ref $url $tmpDir
            } | Out-Null
            $payloadDir = $tmpDir
        }

        $commit = (@(Invoke-Native -What "git rev-parse HEAD" -Command { git -C $tmpDir rev-parse HEAD }) | Select-Object -Last 1).Trim()

        if (-not (Test-Path -LiteralPath (Join-Path $payloadDir "SKILL.md"))) {
            throw "Fetched payload missing SKILL.md at $payloadDir"
        }

        New-Item -ItemType Directory -Path (Split-Path -Parent $StageDir) -Force | Out-Null
        if (Test-Path -LiteralPath $StageDir) { Remove-Item -LiteralPath $StageDir -Recurse -Force }
        Copy-Item -LiteralPath $payloadDir -Destination $StageDir -Recurse -Force
        $stageGit = Join-Path $StageDir ".git"
        if (Test-Path -LiteralPath $stageGit) { Remove-Item -LiteralPath $stageGit -Recurse -Force }
        return $commit
    } finally {
        if (Test-Path -LiteralPath $tmpDir) {
            Remove-Item -LiteralPath $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# Replaces $DestDir with $StageDir, keeping the old copy until the swap succeeds.
function Switch-StagedDirectory {
    param([string]$StageDir, [string]$DestDir)
    $oldDir = "$DestDir.old"
    if (Test-Path -LiteralPath $oldDir) { Remove-Item -LiteralPath $oldDir -Recurse -Force }
    $hadOld = Test-Path -LiteralPath $DestDir
    if ($hadOld) { Move-Item -LiteralPath $DestDir -Destination $oldDir }
    try {
        Move-Item -LiteralPath $StageDir -Destination $DestDir
    } catch {
        if ($hadOld) { Move-Item -LiteralPath $oldDir -Destination $DestDir }
        throw
    }
    if ($hadOld) { Remove-Item -LiteralPath $oldDir -Recurse -Force -ErrorAction SilentlyContinue }
}

function Get-FrontmatterEnd {
    param([string[]]$Lines)
    if ($Lines.Count -lt 3 -or $Lines[0].Trim() -ne "---") { return -1 }
    for ($i = 1; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i].Trim() -eq "---") { return $i }
    }
    return -1
}

function Get-NormalizedText {
    param([string]$Text)
    return ([regex]::Replace($Text, "\s+", " ")).Trim()
}

# Appends $Suffix to the frontmatter 'description' value, whatever YAML form
# it uses (block scalar, quoted, plain). Idempotent.
function Add-DescriptionSuffix {
    param([string]$Text, [string]$Suffix, [string]$SkillName)
    $lines = $Text -split "`n"
    $fmEnd = Get-FrontmatterEnd -Lines $lines
    if ($fmEnd -lt 0) { throw "Override patch failed for ${SkillName}: YAML frontmatter not found." }

    $descIdx = -1
    for ($i = 1; $i -lt $fmEnd; $i++) {
        if ($lines[$i] -match '^description\s*:') { $descIdx = $i; break }
    }
    if ($descIdx -lt 0) { throw "Override patch failed for ${SkillName}: 'description' key not found in frontmatter." }

    $last = $descIdx
    for ($i = $descIdx + 1; $i -lt $fmEnd; $i++) {
        if ($lines[$i] -match '^\s+\S') { $last = $i }
        elseif ($lines[$i].Trim() -eq "") { continue }
        else { break }
    }

    $region = ($lines[$descIdx..$last] -join " ")
    if ((Get-NormalizedText $region).Contains((Get-NormalizedText $Suffix))) {
        return $Text
    }

    $list = New-Object System.Collections.ArrayList
    [void]$list.AddRange($lines)
    $value = ($lines[$descIdx] -replace '^description\s*:\s*', '')
    $indent = "  "
    if ($last -gt $descIdx) {
        $indent = [regex]::Match($lines[$descIdx + 1], '^\s+').Value
    }

    if ($value -match '^[>|][+-]?\d*\s*$') {
        [void]$list.Insert($last + 1, $indent + $Suffix)
    } elseif ($value.StartsWith('"')) {
        $line = [string]$list[$last]
        $q = $line.LastIndexOf('"')
        $escaped = $Suffix.Replace('\', '\\').Replace('"', '\"')
        $list[$last] = $line.Substring(0, $q) + " " + $escaped + $line.Substring($q)
    } elseif ($value.StartsWith("'")) {
        $line = [string]$list[$last]
        $q = $line.LastIndexOf("'")
        $list[$last] = $line.Substring(0, $q) + " " + $Suffix.Replace("'", "''") + $line.Substring($q)
    } elseif ($last -gt $descIdx) {
        [void]$list.Insert($last + 1, $indent + $Suffix)
    } else {
        $combined = ($value.Trim() + " " + $Suffix).Replace('\', '\\').Replace('"', '\"')
        $list[$descIdx] = 'description: "' + $combined + '"'
    }
    return (@($list) -join "`n")
}

# Inserts or refreshes the marker-delimited override section before $Anchor.
function Set-OverrideSection {
    param([string]$Text, [string]$Content, [string]$Anchor, [string]$SkillName)
    $block = $overrideBegin + "`n" + $Content + "`n" + $overrideEnd
    $ord = [System.StringComparison]::Ordinal

    $beginIdx = $Text.IndexOf($overrideBegin, $ord)
    if ($beginIdx -ge 0) {
        if ($Text.IndexOf($overrideBegin, $beginIdx + 1, $ord) -ge 0) {
            throw "Override patch failed for ${SkillName}: duplicate override markers in SKILL.md."
        }
        $endIdx = $Text.IndexOf($overrideEnd, $beginIdx, $ord)
        if ($endIdx -lt 0) {
            throw "Override patch failed for ${SkillName}: begin marker without end marker in SKILL.md."
        }
        return $Text.Substring(0, $beginIdx) + $block + $Text.Substring($endIdx + $overrideEnd.Length)
    }

    $anchorMatch = [regex]::Match($Text, "(?m)^" + [regex]::Escape($Anchor) + "[ \t]*$")
    if (-not $anchorMatch.Success) {
        throw "Override patch failed for ${SkillName}: anchor line '$Anchor' not found in SKILL.md."
    }
    $anchorIdx = $anchorMatch.Index

    # Migrate a legacy, marker-less section that starts with the same header.
    $header = ($Content -split "`n")[0].Trim()
    $legacyIdx = $Text.IndexOf($header, $ord)
    $cut = if ($legacyIdx -ge 0 -and $legacyIdx -lt $anchorIdx) { $legacyIdx } else { $anchorIdx }
    return $Text.Substring(0, $cut).TrimEnd() + "`n`n" + $block + "`n`n" + $Text.Substring($anchorIdx)
}

function Test-SkillMd {
    param([string]$Path, [string]$ExpectedName)
    if (Get-Command uv -ErrorAction SilentlyContinue) {
        Invoke-Native -What "SKILL.md validation for $ExpectedName" -Command {
            uv run --quiet --no-project --script $lintScript --require-yaml --skill-md $Path --expect-name $ExpectedName
        } | Out-Null
        return
    }
    Write-Warning "uv not found; running a basic frontmatter check for $ExpectedName instead of full YAML validation."
    $lines = ([System.IO.File]::ReadAllText($Path)).Replace("`r`n", "`n") -split "`n"
    $fmEnd = Get-FrontmatterEnd -Lines $lines
    if ($fmEnd -lt 2) { throw "SKILL.md validation for ${ExpectedName}: frontmatter missing, empty or unclosed." }
    $fm = $lines[1..($fmEnd - 1)]
    if (-not ($fm -match "^name:\s*['`"]?$([regex]::Escape($ExpectedName))['`"]?\s*$")) {
        throw "SKILL.md validation for ${ExpectedName}: 'name' missing or mismatched."
    }
    if (-not ($fm -match '^description\s*:')) {
        throw "SKILL.md validation for ${ExpectedName}: 'description' missing."
    }
}

# Applies description_append and the override section, validates the result
# before writing it back.
function Update-ThirdPartySkillMd {
    param([object]$Spec, [string]$SpecDir, [string]$SkillDir)
    $skillMdPath = Join-Path $SkillDir "SKILL.md"
    if (-not (Test-Path -LiteralPath $skillMdPath)) {
        throw "Cannot patch missing file: $skillMdPath"
    }
    $raw = [System.IO.File]::ReadAllText($skillMdPath, $utf8NoBom)
    $text = $raw.Replace("`r`n", "`n")

    if ($Spec.description_append) {
        $text = Add-DescriptionSuffix -Text $text -Suffix ([string]$Spec.description_append) -SkillName $Spec.name
    }
    if ($Spec.override_file) {
        if (-not $Spec.override_anchor) {
            throw "source.json for $($Spec.name) sets override_file without override_anchor."
        }
        $ovrPath = Join-Path $SpecDir $Spec.override_file
        if (-not (Test-Path -LiteralPath $ovrPath)) {
            throw "Override file not found: $ovrPath"
        }
        $ovrContent = ([System.IO.File]::ReadAllText($ovrPath, $utf8NoBom)).Replace("`r`n", "`n").Trim()
        $text = Set-OverrideSection -Text $text -Content $ovrContent -Anchor ([string]$Spec.override_anchor) -SkillName $Spec.name
    }

    $validateDir = Join-Path $env:TEMP ("agent-skills-validate-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    New-Item -ItemType Directory -Path $validateDir -Force | Out-Null
    try {
        $validatePath = Join-Path $validateDir "SKILL.md"
        Write-Utf8File -Path $validatePath -Text $text
        Test-SkillMd -Path $validatePath -ExpectedName ([string]$Spec.name)
    } finally {
        Remove-Item -LiteralPath $validateDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    if ($text -ne $raw) {
        Write-Utf8File -Path $skillMdPath -Text $text
        Write-Host "  [patched] $skillMdPath"
    } else {
        Write-Host "  [ok] overrides already applied: $skillMdPath"
    }
}

function Set-SourceJsonPin {
    param([string]$SpecPath, [string]$Ref, [string]$Commit)
    $raw = [System.IO.File]::ReadAllText($SpecPath, $utf8NoBom)
    foreach ($field in @("version", "commit")) {
        if (-not ([regex]::IsMatch($raw, '"' + $field + '"\s*:\s*"[^"]*"'))) {
            throw "Cannot update pin: field '$field' not found in $SpecPath"
        }
    }
    $raw = [regex]::Replace($raw, '("version"\s*:\s*")[^"]*(")', ('${1}' + $Ref + '${2}'))
    $raw = [regex]::Replace($raw, '("commit"\s*:\s*")[^"]*(")', ('${1}' + $Commit + '${2}'))
    Write-Utf8File -Path $SpecPath -Text $raw
}

function Sync-ThirdPartyPythonEnv {
    param(
        [object]$Spec,
        [string]$VendorDir,
        [switch]$ForceSync
    )
    if (-not $Spec.venv_dir) { return }
    $envRoot = [Environment]::ExpandEnvironmentVariables([string]$Spec.venv_dir)
    $venvDir = Join-Path $envRoot ".venv"
    $pythonExe = Join-Path $venvDir "Scripts\python.exe"
    $reqFile = if ($Spec.requirements) { Join-Path $VendorDir $Spec.requirements } else { $null }
    $hasReq = [bool]($reqFile -and (Test-Path -LiteralPath $reqFile))
    $stampFile = Join-Path $envRoot ".requirements.sha256"
    $reqHash = if ($hasReq) { (Get-FileHash -LiteralPath $reqFile -Algorithm SHA256).Hash } else { "none" }
    $stamp = if (Test-Path -LiteralPath $stampFile) { ([System.IO.File]::ReadAllText($stampFile)).Trim() } else { "" }

    if ((Test-Path -LiteralPath $pythonExe) -and (-not $ForceSync) -and ($stamp -eq $reqHash)) {
        Write-Host "  [ok] python env up to date: $pythonExe"
        return
    }

    if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
        Write-Warning "uv not found in PATH; install uv and re-run setup.ps1 to prepare $envRoot"
        return
    }

    New-Item -ItemType Directory -Path $envRoot -Force | Out-Null
    Write-Host "  [venv] preparing $venvDir..."
    Invoke-Native -What "uv venv $venvDir" -Command { uv venv --quiet --allow-existing $venvDir } | Out-Null
    if ($hasReq) {
        $lockFile = Join-Path $envRoot "requirements.lock.txt"
        Write-Host "  [venv] resolving $reqFile..."
        Invoke-Native -What "uv pip compile $reqFile" -Command {
            uv pip compile --quiet --python $pythonExe $reqFile -o $lockFile
        } | Out-Null
        Write-Host "  [venv] syncing exact dependency set..."
        Invoke-Native -What "uv pip sync $lockFile" -Command {
            uv pip sync --quiet --python $pythonExe $lockFile
        } | Out-Null
    }
    Write-Utf8File -Path $stampFile -Text "$reqHash`n"
    Write-Host "  [venv] ready: $pythonExe"
}

function Test-ManagedTarget {
    param([string]$Target, [string[]]$Prefixes)
    if (-not $Target) { return $false }
    foreach ($pfx in $Prefixes) {
        if ($Target.StartsWith($pfx, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-LinkTarget {
    param([object]$Item)
    $t = $Item.Target | Select-Object -First 1
    if ($t) { return [string]$t }
    return $null
}

function Remove-LinkOnly {
    param([object]$Item)
    # Deletes the reparse point itself; never touches the link target.
    if ($Item.PSIsContainer) {
        [System.IO.Directory]::Delete($Item.FullName)
    } else {
        [System.IO.File]::Delete($Item.FullName)
    }
}

function Remove-StaleJunctions {
    param(
        [string]$TargetRoot,
        [string[]]$ManagedPrefixes
    )
    if (-not (Test-Path -LiteralPath $TargetRoot)) { return }
    Get-ChildItem -LiteralPath $TargetRoot -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $isReparse = [bool]($_.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
        if (-not $isReparse) { return }
        $rawTarget = Get-LinkTarget -Item $_
        if ((Test-ManagedTarget -Target $rawTarget -Prefixes $ManagedPrefixes) -and (-not (Test-Path -LiteralPath $rawTarget))) {
            Remove-LinkOnly -Item $_
            Write-Host "  [pruned] $($_.FullName) (broken target: $rawTarget)"
        }
    }
}

function Set-SkillJunction {
    param(
        [string]$LinkPath,
        [string]$TargetPath,
        [string]$BackupRoot,
        [string[]]$ManagedPrefixes,
        [switch]$ReplaceExisting
    )
    $parent = Split-Path -Parent $LinkPath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $existing = Get-ItemSafe -Path $LinkPath
    if ($null -ne $existing) {
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $isReparse = [bool]($existing.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
        if ($isReparse) {
            $currentTarget = Get-LinkTarget -Item $existing
            $resolvedCurrent = if ($currentTarget -and (Test-Path -LiteralPath $currentTarget)) {
                (Resolve-Path -LiteralPath $currentTarget).Path
            } else { $null }
            $resolvedWant = (Resolve-Path -LiteralPath $TargetPath).Path
            if ($resolvedCurrent -and ($resolvedCurrent -ieq $resolvedWant)) {
                Write-Host "  [ok] $LinkPath -> $TargetPath"
                return
            }
            if (-not (Test-ManagedTarget -Target $currentTarget -Prefixes $ManagedPrefixes)) {
                if (-not $ReplaceExisting) {
                    throw "$LinkPath is a link to '$currentTarget', which this repo does not manage. Re-run with -Force to replace it (the old target is recorded under $BackupRoot)."
                }
                New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
                $note = Join-Path $BackupRoot "$($existing.Name)-$stamp.link.txt"
                Write-Utf8File -Path $note -Text "$LinkPath -> $currentTarget`n"
                Write-Host "  [backup] old link target recorded in $note"
            }
            Remove-LinkOnly -Item $existing
        } elseif ($ReplaceExisting) {
            $backupDir = Join-Path $BackupRoot "$($existing.Name)-$stamp"
            New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
            Move-Item -LiteralPath $LinkPath -Destination $backupDir
            Write-Host "  [backup] $LinkPath -> $backupDir"
        } else {
            throw "Target already exists as a real directory: $LinkPath. Re-run with -Force to move it to $BackupRoot and link."
        }
    }

    New-Item -ItemType Junction -Path $LinkPath -Target $TargetPath | Out-Null
    Write-Host "  [linked] $LinkPath -> $TargetPath"
}

function Format-CompactJson {
    param([string]$RawJson)
    $sb = New-Object System.Text.StringBuilder
    $indent = 0
    $inString = $false
    $escaped = $false
    for ($i = 0; $i -lt $RawJson.Length; $i++) {
        $ch = $RawJson[$i]
        if ($inString) {
            [void]$sb.Append($ch)
            if ($escaped) {
                $escaped = $false
            } elseif ($ch -eq '\') {
                $escaped = $true
            } elseif ($ch -eq '"') {
                $inString = $false
            }
            continue
        }
        if ($ch -eq '{' -or $ch -eq '[') {
            $closer = if ($ch -eq '{') { '}' } else { ']' }
            $j = $i + 1
            while ($j -lt $RawJson.Length -and [char]::IsWhiteSpace($RawJson[$j])) { $j++ }
            if ($j -lt $RawJson.Length -and $RawJson[$j] -eq $closer) {
                [void]$sb.Append([string]$ch + $closer)
                $i = $j
                continue
            }
        }
        switch ($ch) {
            '"' { $inString = $true; [void]$sb.Append($ch) }
            '{' { $indent++; [void]$sb.Append("{`n" + ("  " * $indent)) }
            '[' { $indent++; [void]$sb.Append("[`n" + ("  " * $indent)) }
            '}' { $indent--; [void]$sb.Append("`n" + ("  " * $indent) + "}") }
            ']' { $indent--; [void]$sb.Append("`n" + ("  " * $indent) + "]") }
            ',' { [void]$sb.Append(",`n" + ("  " * $indent)) }
            ':' { [void]$sb.Append(": ") }
            default {
                if (-not [char]::IsWhiteSpace($ch)) {
                    [void]$sb.Append($ch)
                }
            }
        }
    }
    return $sb.ToString()
}

# ---------------------------------------------------------------------------
# Step 1: Collect self-authored skills
# ---------------------------------------------------------------------------
$allSkills = @()
Get-ChildItem -LiteralPath $skillsSrc -Directory | Where-Object { -not $_.Name.StartsWith(".") } | Sort-Object Name | ForEach-Object {
    if (-not (Test-Path -LiteralPath (Join-Path $_.FullName "SKILL.md"))) {
        Write-Warning "Skipping $($_.FullName): no SKILL.md"
        return
    }
    $allSkills += [PSCustomObject]@{ Name = $_.Name; Path = $_.FullName; Kind = "self" }
}

# ---------------------------------------------------------------------------
# Step 2: Sync pinned third-party skills into vendor/
# ---------------------------------------------------------------------------
if ((-not $SkipThirdParty) -and (Test-Path -LiteralPath $thirdPartyRoot)) {
    Write-Host "Syncing third-party skills ($vendorRoot):"
    $specDirs = Get-ChildItem -LiteralPath $thirdPartyRoot -Directory | Sort-Object Name
    foreach ($specDir in $specDirs) {
        $specPath = Join-Path $specDir.FullName "source.json"
        if (-not (Test-Path -LiteralPath $specPath)) { continue }
        $spec = Get-Content -LiteralPath $specPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $destDir = Join-Path $vendorRoot $spec.name
        $pinnedRef = [string]$spec.version
        $pinnedCommit = if ($spec.PSObject.Properties.Name -contains "commit") { [string]$spec.commit } else { "" }

        if ($UpgradeThirdParty) {
            $ref = Resolve-LatestRelease -UpstreamUrl ([string]$spec.upstream)
            $expectedCommit = ""
            Write-Host "  [upgrade] $($spec.name): pinned $pinnedRef -> latest release $ref"
        } elseif ($pinnedRef -eq "latest") {
            Write-Warning "source.json for $($spec.name) is not pinned (version 'latest'). Run with -UpgradeThirdParty to pin a release and commit."
            $ref = Resolve-LatestRelease -UpstreamUrl ([string]$spec.upstream)
            $expectedCommit = ""
        } else {
            $ref = $pinnedRef
            $expectedCommit = $pinnedCommit
            if (-not $expectedCommit) {
                Write-Warning "source.json for $($spec.name) pins version '$ref' without a commit SHA; the fetched content cannot be verified."
            }
        }

        $current = Read-SourceRef -SkillDir $destDir
        $needFetch = $UpdateThirdParty -or $UpgradeThirdParty -or
            (-not (Test-Path -LiteralPath (Join-Path $destDir "SKILL.md"))) -or
            ($null -eq $current) -or
            ($expectedCommit -and ($current.Commit -ne $expectedCommit)) -or
            ((-not $expectedCommit) -and ($current.Ref -ne $ref))

        if ($needFetch) {
            $stageDir = "$destDir.staging"
            try {
                $commit = Get-ThirdPartyPayload -Spec $spec -Ref $ref -StageDir $stageDir
                if ($expectedCommit -and ($commit -ne $expectedCommit)) {
                    throw "Commit mismatch for $($spec.name)@${ref}: source.json pins $expectedCommit but upstream resolved to $commit. The tag may have moved upstream; review it before re-pinning."
                }
                Update-ThirdPartySkillMd -Spec $spec -SpecDir $specDir.FullName -SkillDir $stageDir
                Write-Utf8File -Path (Join-Path $stageDir ".source-ref") -Text "$ref`n$commit`n"
                Switch-StagedDirectory -StageDir $stageDir -DestDir $destDir
                Write-Host "  [fetched] $destDir ($ref, $commit)"
            } finally {
                if (Test-Path -LiteralPath $stageDir) {
                    Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
            if ($UpgradeThirdParty -and (($ref -ne $pinnedRef) -or ($commit -ne $pinnedCommit))) {
                Set-SourceJsonPin -SpecPath $specPath -Ref $ref -Commit $commit
                Write-Host "  [pinned] $specPath -> $ref ($commit). Review and commit this change."
            }
        } else {
            Write-Host "  [ok] vendor at pinned $($current.Ref) ($($current.Commit)): $destDir"
            Update-ThirdPartySkillMd -Spec $spec -SpecDir $specDir.FullName -SkillDir $destDir
        }

        if ($SkipPythonEnv) {
            Write-Host "  [skip] python env (-SkipPythonEnv)"
        } else {
            Sync-ThirdPartyPythonEnv -Spec $spec -VendorDir $destDir -ForceSync:($UpdateThirdParty -or $UpgradeThirdParty)
        }

        $allSkills += [PSCustomObject]@{ Name = $spec.name; Path = $destDir; Kind = "vendor" }
    }
}

$duplicates = @($allSkills | Group-Object Name | Where-Object { $_.Count -gt 1 })
if ($duplicates.Count -gt 0) {
    $detail = ($duplicates | ForEach-Object { "$($_.Name): " + (($_.Group | ForEach-Object { $_.Path }) -join ", ") }) -join "; "
    throw "Duplicate skill names between skills/ and third-party/: $detail"
}

$skillNames = @($allSkills | ForEach-Object { $_.Name } | Sort-Object -Unique)
$managedPrefixes = @(
    ($skillsSrc.TrimEnd('\') + '\'),
    ($vendorRoot.TrimEnd('\') + '\')
)

# ---------------------------------------------------------------------------
# Step 3: Link into Codex (and optionally WorkBuddy)
# ---------------------------------------------------------------------------
$codexRoot = Join-Path $env:USERPROFILE ".codex\skills"
$linkTargets = @(@{ Label = "Codex"; Root = $codexRoot; Backup = (Join-Path $backupBase "codex") })
if ($IncludeWorkBuddy) {
    $linkTargets += @{ Label = "WorkBuddy"; Root = (Join-Path $env:USERPROFILE ".workbuddy\skills"); Backup = (Join-Path $backupBase "workbuddy") }
}
foreach ($lt in $linkTargets) {
    Write-Host "Linking skills into $($lt.Label) ($($lt.Root)):"
    $legacyBackup = Join-Path $lt.Root ".backup"
    if (Test-Path -LiteralPath $legacyBackup) {
        Write-Warning "Legacy backup folder inside the skills root: $legacyBackup. Move it to $($lt.Backup) so agents do not discover old copies."
    }
    Remove-StaleJunctions -TargetRoot $lt.Root -ManagedPrefixes $managedPrefixes
    foreach ($sk in $allSkills) {
        Set-SkillJunction -LinkPath (Join-Path $lt.Root $sk.Name) -TargetPath $sk.Path -BackupRoot $lt.Backup `
            -ManagedPrefixes $managedPrefixes -ReplaceExisting:$Force
    }
}

function Format-ManifestPath {
    param([string]$Path)
    if (-not $Path) { return "" }
    return $Path.Replace('\', '/').TrimEnd('/')
}

# ---------------------------------------------------------------------------
# Step 4: Sync Antigravity skills.json (direct real dirs; avoids NTFS junctions)
# ---------------------------------------------------------------------------
if (-not $SkipAntigravity) {
    $agyDir = Join-Path $env:USERPROFILE ".gemini\config"
    $agyConfig = Join-Path $agyDir "skills.json"
    Write-Host "Syncing Antigravity skills.json ($agyConfig):"

    $selfSkillNames = @($allSkills | Where-Object { $_.Kind -eq "self" } | ForEach-Object { $_.Name } | Sort-Object -Unique)
    $vendorSkillNames = @($allSkills | Where-Object { $_.Kind -eq "vendor" } | ForEach-Object { $_.Name } | Sort-Object -Unique)
    $skillsEntryPath = Format-ManifestPath -Path $skillsSrc
    $vendorEntryPath = Format-ManifestPath -Path $vendorRoot
    $codexEntryPath = Format-ManifestPath -Path $codexRoot

    $desiredSpecs = @()
    if ($selfSkillNames.Count -gt 0) {
        $desiredSpecs += [PSCustomObject]@{ Path = $skillsEntryPath; Names = @($selfSkillNames) }
    }
    if ($vendorSkillNames.Count -gt 0) {
        $desiredSpecs += [PSCustomObject]@{ Path = $vendorEntryPath; Names = @($vendorSkillNames) }
    }

    $rawConfig = if (Test-Path -LiteralPath $agyConfig) { [System.IO.File]::ReadAllText($agyConfig, $utf8NoBom) } else { "" }
    if ([string]::IsNullOrWhiteSpace($rawConfig)) {
        New-Item -ItemType Directory -Path $agyDir -Force | Out-Null
        $createdEntries = @()
        foreach ($spec in $desiredSpecs) {
            $createdEntries += [ordered]@{
                path = $spec.Path
                include_only = @($spec.Names)
            }
        }
        $configObj = [ordered]@{
            entries = @($createdEntries)
        }
        $formatted = Format-CompactJson -RawJson ($configObj | ConvertTo-Json -Depth 10 -Compress)
        Write-Utf8File -Path $agyConfig -Text ($formatted + "`n")
        foreach ($spec in $desiredSpecs) {
            Write-Host "  [created] $($spec.Path) include_only = $($spec.Names -join ', ')"
        }
    } else {
        $json = $rawConfig | ConvertFrom-Json
        if ($null -eq $json -or -not ($json -is [System.Management.Automation.PSCustomObject])) {
            throw "Unexpected content in ${agyConfig}: expected a JSON object."
        }
        if (-not ($json.PSObject.Properties.Name -contains "entries")) {
            $json | Add-Member -NotePropertyName "entries" -NotePropertyValue @()
        }

        $matchedPaths = @()
        $nextEntries = @()
        foreach ($entry in @($json.entries | Where-Object { $null -ne $_ })) {
            $normPath = Format-ManifestPath -Path ([string]$entry.path)

            # Migrate legacy ~/.codex/skills junction entry (Antigravity on Windows skips NTFS junctions)
            if (($normPath -ieq "~/.codex/skills") -or ($normPath -ieq $codexEntryPath)) {
                if (-not ($entry.PSObject.Properties.Name -contains "include_only")) {
                    $nextEntries += $entry
                    continue
                }
                $origNames = @($entry.include_only)
                $remaining = @()
                foreach ($existingName in $origNames) {
                    $linkPath = Join-Path $codexRoot $existingName
                    $linkItem = Get-ItemSafe -Path $linkPath
                    $isManagedLink = $false
                    if (($null -ne $linkItem) -and [bool]($linkItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
                        $linkTarget = Get-LinkTarget -Item $linkItem
                        $isManagedLink = Test-ManagedTarget -Target $linkTarget -Prefixes $managedPrefixes
                    }
                    if (($existingName -notin $skillNames) -and (-not $isManagedLink) -and (Test-Path -LiteralPath $linkPath)) {
                        $remaining += $existingName
                    }
                }
                if ($remaining.Count -gt 0) {
                    $entry.include_only = @($remaining)
                    $nextEntries += $entry
                    if ($remaining.Count -lt $origNames.Count) {
                        Write-Host "  [migrated] $($entry.path) kept non-repo skills: $($remaining -join ', ')"
                    } else {
                        Write-Host "  [ok] $($entry.path) kept non-repo skills: $($remaining -join ', ')"
                    }
                } else {
                    Write-Host "  [migrated] removed legacy junction entry $($entry.path)"
                }
                continue
            }

            $matchedSpec = $desiredSpecs | Where-Object { $_.Path -ieq $normPath } | Select-Object -First 1
            if ($null -ne $matchedSpec) {
                if ($matchedSpec.Path -in $matchedPaths) {
                    continue
                }
                $matchedPaths += $matchedSpec.Path
                $entry.path = $matchedSpec.Path
                if (-not ($entry.PSObject.Properties.Name -contains "include_only")) {
                    Write-Host "  [ok] $($matchedSpec.Path) entry has no include_only; every skill in it is already visible."
                } else {
                    $entry.include_only = @($matchedSpec.Names)
                    Write-Host "  [synced] $($matchedSpec.Path) include_only = $($matchedSpec.Names -join ', ')"
                }
                $nextEntries += $entry
                continue
            }

            if (($normPath -ieq $vendorEntryPath) -and ($vendorSkillNames.Count -eq 0)) {
                if ($SkipThirdParty) {
                    $nextEntries += $entry
                } else {
                    Write-Host "  [removed] empty vendor entry $($entry.path)"
                }
                continue
            }

            $nextEntries += $entry
        }

        foreach ($spec in $desiredSpecs) {
            if ($spec.Path -notin $matchedPaths) {
                $nextEntries += [ordered]@{
                    path = $spec.Path
                    include_only = @($spec.Names)
                }
                Write-Host "  [added] $($spec.Path) include_only = $($spec.Names -join ', ')"
            }
        }

        $json.entries = @($nextEntries)
        $formatted = Format-CompactJson -RawJson ($json | ConvertTo-Json -Depth 10 -Compress)
        Write-Utf8File -Path $agyConfig -Text ($formatted + "`n")
    }
}

Write-Host "Done."
