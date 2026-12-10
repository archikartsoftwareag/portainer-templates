<#
.SYNOPSIS
    Fuegt eine neue ALKIS-Version zu den Portainer-Templates hinzu.

.DESCRIPTION
    - Legt docker-compose.alkis_v<X>.yml an (Kopie der neuesten vorhandenen ALKIS-Compose-Datei,
      Image-Tags auf 4.<X> umgestellt).
    - archikart-templates.json    (v2): neuer ALKIS-Eintrag ganz oben in "templates" (neueste zuerst).
    - archikart-templates.v3.json (v3): neuer ALKIS-Eintrag am Ende mit id = hoechste id + 1.

    Vorlage fuer den neuen Eintrag ist jeweils der neueste vorhandene ALKIS-Eintrag der Datei, damit
    geaenderte env-Defaults usw. uebernommen werden. Titel, Note, Description und Stackfile werden neu
    gesetzt. Die Dateien werden textuell erweitert (Formatierung bleibt erhalten), als UTF-8 ohne BOM
    mit LF geschrieben und danach als JSON validiert.

.PARAMETER Version
    Die ALKIS-Version, z.B. 82 oder 4.82.

.PARAMETER Description
    Optional: Beschreibungstext. Standard: "Fuer ALKIS ab 4.<X>.0".

.PARAMETER DryRun
    Nur anzeigen, was passieren wuerde; nichts schreiben.

.PARAMETER SourceRegistry
    Quell-Registry, in der die Images vor dem Anlegen gesucht werden. docker.archikart.de ist nur ein
    Spiegel, der Images erst beim ersten Pull kopiert - daher wird hier die Quelle geprueft.
    Standard: nexus01.archikart.de:6000. Voraussetzung: docker login fuer diese Registry.

.PARAMETER SkipImageCheck
    Die Pruefung der Images ueberspringen (z.B. wenn die Images erst spaeter gebaut werden).

.EXAMPLE
    .\add-alkis-version.ps1 -Version 82
.EXAMPLE
    .\add-alkis-version.ps1 4.82 -DryRun
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Version,

    [string]$Description,

    [switch]$DryRun,

    [string]$SourceRegistry = 'nexus01.archikart.de:6000',

    [switch]$SkipImageCheck
)

$ErrorActionPreference = 'Stop'
$repo = $PSScriptRoot
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# --- Version normalisieren: "82" / "4.82" / "v82" -> Minor 82 ---------------------------------
if ($Version -notmatch '^(?:v|4\.)?(\d{2,3})$') {
    throw "Ungueltige Version '$Version'. Erwartet z.B. 82 oder 4.82."
}
$minor     = [int]$Matches[1]
$full      = "4.$minor"
$stackfile = "docker-compose.alkis_v$minor.yml"
$title     = "Archikart ALKIS $full"
if (-not $Description) { $Description = "F$([char]0xFC)r ALKIS ab $full.0" }

function Read-Text([string]$path) {
    # Dateien sind UTF-8 (ohne BOM); Zeilenenden auf LF normalisieren
    return ([IO.File]::ReadAllText($path, $utf8NoBom)) -replace "`r`n", "`n"
}

function Write-Text([string]$path, [string]$text) {
    if ($DryRun) { Write-Host "  [DryRun] wuerde schreiben: $path"; return }
    [IO.File]::WriteAllText($path, $text, $utf8NoBom)
    Write-Host "  geschrieben: $path"
}

function ConvertTo-JsonString([string]$s) {
    # JSON-Escaping fuer einen String-Wert (ohne Anfuehrungszeichen aussen)
    return $s.Replace('\', '\\').Replace('"', '\"')
}

# Liefert alle ALKIS-Bloecke (Template-Objekte auf Einrueckungsebene 8) einer Template-Datei
function Get-AlkisBlocks([string[]]$lines) {
    $blocks = @()
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*"title":\s*"Archikart ALKIS 4\.(\d+)"') {
            $ver = [int]$Matches[1]
            $start = $i; while ($lines[$start] -notmatch '^        \{\s*$') { $start-- }
            $end   = $i; while ($lines[$end]   -notmatch '^        \},?\s*$') { $end++ }
            $blocks += [pscustomobject]@{ Version = $ver; Start = $start; End = $end }
        }
    }
    return $blocks
}

# Baut aus einem vorhandenen Block den neuen (ohne abschliessendes Komma)
function New-AlkisBlock([string[]]$lines, $src, [Nullable[int]]$newId) {
    $block = $lines[$src.Start..$src.End] -join "`n"
    $block = $block -replace '\},?\s*$', '}'
    $t = ConvertTo-JsonString $title
    $d = ConvertTo-JsonString $Description
    $block = $block -replace '("title":\s*)"[^"\n]*"',       "`$1`"$t`""
    $block = $block -replace '("note":\s*)"[^"\n]*"',        "`$1`"<b>$t</b>`""
    $block = $block -replace '("description":\s*)"F.r ALKIS[^"\n]*"', "`$1`"$d`""
    $block = $block -replace '("description":\s*)"Aktualisiert am[^"\n]*"', "`$1`"$d`""
    $block = $block -replace '("stackfile":\s*)"[^"\n]*"',   "`$1`"$stackfile`""
    if ($null -ne $newId) {
        $block = $block -replace '("id":\s*)\d+', "`${1}$newId"
    }
    return $block
}

function Test-Json([string]$text, [string]$name) {
    try { $null = $text | ConvertFrom-Json }
    catch { throw "Ergebnis fuer $name ist kein gueltiges JSON: $($_.Exception.Message)" }
}

Write-Host "ALKIS $full hinzufuegen (Stackfile $stackfile)$(if ($DryRun) { ' - DryRun' })"

# --- Vorpruefungen -------------------------------------------------------------------------------
$v2Path = Join-Path $repo 'archikart-templates.json'
$v3Path = Join-Path $repo 'archikart-templates.v3.json'
$ymlPath = Join-Path $repo $stackfile

foreach ($p in @($v2Path, $v3Path)) {
    if (-not (Test-Path $p)) { throw "Datei fehlt: $p" }
    if ((Read-Text $p) -match [regex]::Escape("`"title`": `"$title`"")) {
        throw "'$title' ist in $(Split-Path $p -Leaf) bereits vorhanden - Abbruch."
    }
}
if (Test-Path $ymlPath) { throw "$stackfile existiert bereits - Abbruch." }

# --- 1. docker-compose.alkis_vX.yml ------------------------------------------------------------
$srcYml = Get-ChildItem $repo -Filter 'docker-compose.alkis_v*.yml' |
    Where-Object { $_.Name -match '^docker-compose\.alkis_v(\d+)\.yml$' } |
    Sort-Object { [int]($_.Name -replace '\D', '') } |
    Select-Object -Last 1
if (-not $srcYml) { throw 'Keine vorhandene docker-compose.alkis_v*.yml als Vorlage gefunden.' }
$srcMinor = [int]($srcYml.Name -replace '\D', '')
if ($srcMinor -ge $minor) {
    Write-Warning "Vorlage $($srcYml.Name) ist nicht aelter als die neue Version $full."
}
$yml = Read-Text $srcYml.FullName
$yml = $yml -replace "(image:\s*\S+):4\.$srcMinor\b", "`${1}:$full"
if ($yml -notmatch [regex]::Escape(":$full")) { throw "Image-Tag in $($srcYml.Name) konnte nicht umgestellt werden." }
Write-Host "Compose: Vorlage $($srcYml.Name)"

# --- Images in der Quell-Registry pruefen (vor dem ersten Schreiben) ---------------------------
if ($SkipImageCheck) {
    Write-Warning 'Image-Pruefung uebersprungen (-SkipImageCheck).'
} else {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        throw 'docker nicht gefunden - Image-Pruefung nicht moeglich (ggf. -SkipImageCheck).'
    }
    # image: <host>/<pfad>:<tag>  ->  <SourceRegistry>/<pfad>:<tag>
    $images = [regex]::Matches($yml, '(?m)^\s*image:\s*["'']?([^\s"'']+)') | ForEach-Object { $_.Groups[1].Value }
    $missing = @()
    foreach ($img in $images) {
        $ref = $SourceRegistry + '/' + ($img -replace '^[^/]+/', '')
        # cmd /c, damit stderr von docker unter PS 5.1 keine Fehler-Records erzeugt
        $out = cmd /c "docker manifest inspect --insecure $ref 2>&1"
        if ($LASTEXITCODE -eq 0) {
            Write-Host "  Image vorhanden: $ref"
        } else {
            Write-Host "  Image FEHLT:     $ref" -ForegroundColor Red
            Write-Host "    $(($out | Select-Object -First 1))"
            $missing += $ref
        }
    }
    if ($missing.Count -gt 0) {
        throw "$($missing.Count) Image(s) nicht in $SourceRegistry gefunden - nichts geschrieben. " +
              "Bei Anmeldefehler: docker login $SourceRegistry. Pruefung abschalten: -SkipImageCheck."
    }
}

Write-Text $ymlPath $yml

# --- 2. archikart-templates.json (v2): neuester Eintrag oben ----------------------------------
$v2Lines = (Read-Text $v2Path) -split "`n"
$v2Src = Get-AlkisBlocks $v2Lines | Sort-Object Version | Select-Object -Last 1
if (-not $v2Src) { throw 'Kein ALKIS-Eintrag in archikart-templates.json gefunden.' }
$v2Block = New-AlkisBlock $v2Lines $v2Src $null
$open = [Array]::FindIndex($v2Lines, [Predicate[string]]{ param($l) $l -match '^    "templates":\s*\[\s*$' })
if ($open -lt 0) { throw '"templates": [ in archikart-templates.json nicht gefunden.' }
$v2New = @($v2Lines[0..$open]) + @($v2Block + ',') + @($v2Lines[($open + 1)..($v2Lines.Count - 1)])
$v2Text = $v2New -join "`n"
Test-Json $v2Text 'archikart-templates.json'
Write-Host "v2: Vorlage ALKIS 4.$($v2Src.Version), neuer Eintrag am Anfang"
Write-Text $v2Path $v2Text

# --- 3. archikart-templates.v3.json: Eintrag am Ende, id = max + 1 ------------------------------
$v3Raw = Read-Text $v3Path
$v3Lines = $v3Raw -split "`n"
$v3Src = Get-AlkisBlocks $v3Lines | Sort-Object Version | Select-Object -Last 1
if (-not $v3Src) { throw 'Kein ALKIS-Eintrag in archikart-templates.v3.json gefunden.' }
$maxId = (($v3Raw | ConvertFrom-Json).templates | Measure-Object -Property id -Maximum).Maximum
$newId = [int]$maxId + 1
$v3Block = New-AlkisBlock $v3Lines $v3Src $newId
# letzte Zeile "        }" vor dem schliessenden "    ]" des templates-Arrays
$close = [Array]::FindLastIndex($v3Lines, [Predicate[string]]{ param($l) $l -match '^    \]\s*$' })
$last = $close - 1
while ($v3Lines[$last] -notmatch '^        \}\s*$') { $last-- }
$v3New = @($v3Lines[0..($last - 1)]) + @('        },') + @($v3Block) + @($v3Lines[($last + 1)..($v3Lines.Count - 1)])
$v3Text = $v3New -join "`n"
Test-Json $v3Text 'archikart-templates.v3.json'
Write-Host "v3: Vorlage ALKIS 4.$($v3Src.Version), neuer Eintrag am Ende mit id $newId"
Write-Text $v3Path $v3Text

Write-Host ''
Write-Host "Fertig. Bitte pruefen (git diff) und committen."
