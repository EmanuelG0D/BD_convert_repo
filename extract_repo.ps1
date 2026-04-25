param(
    [Parameter(Mandatory=$true)]
    [string]$DbUrl,

    [string]$OutputDir = ".",
    [string]$PgDumpExe = "pg_dump"
)

$ErrorActionPreference = 'Stop'

function Get-CleanName([string]$raw) {
    $clean = $raw.Trim()
    if ($clean -match '^(?<base>[^()]+)\(') {
        $clean = $Matches['base']
    }
    $clean = $clean -replace '[;]', ''
    $clean = $clean -replace '\s+', '_'
    $clean = $clean -replace '[^a-zA-Z0-9_]', ''
    $clean = $clean.Trim('_')
    if ([string]::IsNullOrWhiteSpace($clean)) { $clean = 'unnamed' }
    if ($clean.Length -gt 100) { $clean = $clean.Substring(0, 100) }
    return $clean
}

function Parse-PostgresUrl([string]$url) {
    $result = [ordered]@{ Host=''; Port=''; Database=''; User=''; Password=''; SSLMode='disable' }
    if (-not $url) { throw 'DbUrl no puede estar vacío.' }
    $fixedUrl = $url -replace '^postgresql://', 'postgres://'
    $uri = [Uri]$fixedUrl
    $result.Host = $uri.Host
    if ($uri.Port -gt 0) { $result.Port = $uri.Port.ToString() }
    $result.Database = $uri.AbsolutePath.TrimStart('/')
    if ($uri.UserInfo) {
        $parts = $uri.UserInfo.Split(':', 2)
        $result.User = $parts[0]
        if ($parts.Count -gt 1) { $result.Password = $parts[1] }
    }
    if ($uri.Query) {
        $query = $uri.Query.TrimStart('?') -split '&' | ForEach-Object {
            $kv = $_ -split '='
            if ($kv.Count -eq 2) { @{ Key=$kv[0]; Value=$kv[1] } }
        }
        foreach ($item in $query) {
            if ($item.Key -eq 'sslmode') { $result.SSLMode = $item.Value }
        }
    }
    return $result
}

$connection = Parse-PostgresUrl $DbUrl
if ([string]::IsNullOrWhiteSpace($connection.Database)) { throw 'No se pudo leer el nombre de la base de datos desde DbUrl.' }

if (-not [string]::IsNullOrWhiteSpace($connection.Password)) {
    $env:PGPASSWORD = $connection.Password
}

if (-not (Test-Path $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir | Out-Null
}

function Resolve-OutputPath([string]$relativePath) {
    if ([string]::IsNullOrWhiteSpace($relativePath)) { return $OutputDir }
    return Join-Path $OutputDir $relativePath
}

$schemaFile = Resolve-OutputPath '_temp_schema.sql'

Write-Host "Exportando esquema desde $($connection.Host):$($connection.Port)/$($connection.Database) usando $PgDumpExe..." -ForegroundColor Cyan
$pgArgs = @(
    '-h', $connection.Host,
    '-p', $connection.Port,
    '-U', $connection.User,
    '-d', $connection.Database,
    '-s',
    '-f', $schemaFile
)

& $PgDumpExe @pgArgs
$exitCode = $LASTEXITCODE
if ($exitCode -ne 0) {
    throw "pg_dump falló con código $exitCode." 
}

if (-not (Test-Path $schemaFile)) {
    throw "No se generó el archivo de esquema temporal: $schemaFile"
}

$content = Get-Content $schemaFile -Raw -Encoding UTF8
if ([string]::IsNullOrWhiteSpace($content)) {
    throw "El archivo de esquema temporal está vacío."
}

# Eliminar comandos de psql de metadatos que no son SQL válido en la carga directa.
$content = ($content -split "`r?`n" | Where-Object { -not ($_ -match '^\s*\\') }) -join "`r`n"

$dirs = @(
    'tables',
    'sequences',
    'functions',
    'functions\maintenance',
    'functions\utils',
    'procedures',
    'triggers',
    'constraints',
    'data',
    'programmable_tasks',
    'test',
    'migrations'
)
foreach ($dir in $dirs) {
    $resolvedDir = Resolve-OutputPath $dir
    if (-not (Test-Path $resolvedDir)) {
        New-Item -ItemType Directory -Path $resolvedDir | Out-Null
    }
}

$pathsToClean = @(
    'tables\tablas.sql',
    'sequences\sequences.sql',
    'sequences\sequence_defaults.sql',
    'constraints\constraints.sql',
    'constraints\pk.sql',
    'constraints\fk.sql',
    'constraints\uk.sql',
    'constraints\ix.sql',
    'migrations\metadata.sql',
    'update_sequences.sql'
)
foreach ($path in $pathsToClean) {
    $resolvedPath = Resolve-OutputPath $path
    if (Test-Path $resolvedPath) { Remove-Item $resolvedPath -Force }
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
function Append-Block([string]$path, [string]$text) {
    $resolvedPath = Resolve-OutputPath $path
    [System.IO.File]::AppendAllText($resolvedPath, $text + "`r`n`r`n", $utf8NoBom)
}

$counts = [ordered]@{ tables=0; functions=0; procedures=0; triggers=0; constraints=0; sequences=0; metadata=0; other=0 }
$triggerFunctionBlocks = @{}
$triggerBlocks = @{}

$blocks = [regex]::Split($content, '(?m)^(?=-- Name:)')

foreach ($block in $blocks) {
    $block = $block.Trim()
    if (-not $block) { continue }

    $firstLine = ($block -split "`r?`n")[0]
    if ($firstLine -match '^-- Name: ([^;]+); Type: ([^;]+);') {
        $name = Get-CleanName($Matches[1])
        $type = $Matches[2].ToLower()
    }
    else {
        $name = 'unnamed'
        $type = 'unknown'
    }

    switch ($type) {
        'table' {
            Append-Block 'tables\tablas.sql' $block
            $counts.tables++
        }
        'view' {
            Append-Block 'tables\tablas.sql' $block
            $counts.tables++
        }
        'sequence' {
            Append-Block 'sequences\sequences.sql' $block
            $counts.sequences++
        }
        'index' {
            Append-Block 'constraints\ix.sql' $block
            $counts.constraints++
        }
        'constraint' {
            $constraintFile = 'constraints\ix.sql'
            if ($block -match '(?i)PRIMARY\s+KEY') { $constraintFile = 'constraints\pk.sql' }
            elseif ($block -match '(?i)FOREIGN\s+KEY') { $constraintFile = 'constraints\fk.sql' }
            elseif ($block -match '(?i)UNIQUE') { $constraintFile = 'constraints\uk.sql' }
            Append-Block $constraintFile $block
            $counts.constraints++
        }
        'fk constraint' {
            $constraintFile = 'constraints\ix.sql'
            if ($block -match '(?i)PRIMARY\s+KEY') { $constraintFile = 'constraints\pk.sql' }
            elseif ($block -match '(?i)FOREIGN\s+KEY') { $constraintFile = 'constraints\fk.sql' }
            elseif ($block -match '(?i)UNIQUE') { $constraintFile = 'constraints\uk.sql' }
            Append-Block $constraintFile $block
            $counts.constraints++
        }
        'schema' {
            if ($name -ne 'public' -or $block -notmatch '(?i)CREATE\s+SCHEMA\s+public') {
                Append-Block 'migrations\metadata.sql' $block
                $counts.metadata++
            }
        }
        'comment' {
            Append-Block 'migrations\metadata.sql' $block
            $counts.metadata++
        }
        'extension' {
            Append-Block 'migrations\metadata.sql' $block
            $counts.metadata++
        }
        'acl' {
            Append-Block 'migrations\metadata.sql' $block
            $counts.metadata++
        }
        'function' {
            $name = if ($name) { $name } else { 'function' }
            $triggerFunctionName = $null
            if ($block -match '(?i)CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+([^\(\s]+)') {
                $triggerFunctionName = Get-CleanName($Matches[1])
            }
            $isTriggerFunction = $block -match '(?i)RETURNS\s+TRIGGER'
            if ($isTriggerFunction -and $triggerFunctionName) {
                $triggerFunctionBlocks[$triggerFunctionName] = $block
                if ($triggerBlocks.ContainsKey($triggerFunctionName)) {
                    foreach ($entry in $triggerBlocks[$triggerFunctionName]) {
                        [System.IO.File]::WriteAllText($entry.path, $block + "`r`n`r`n" + $entry.content, $utf8NoBom)
                    }
                    $triggerBlocks.Remove($triggerFunctionName)
                }
                $counts.functions++
                continue
            }

            $folder = 'functions'
            if ($name -match '(?i)^fn_mantenimiento_') { $folder = 'functions\maintenance' }
            elseif ($name -match '(?i)^any_element_to_string$') { $folder = 'functions\utils' }
            $path = Resolve-OutputPath (Join-Path $folder "$name.sql")
            [System.IO.File]::WriteAllText($path, $block, $utf8NoBom)
            $counts.functions++
        }
        'procedure' {
            $name = if ($name) { $name } else { 'procedure' }
            $path = Resolve-OutputPath (Join-Path 'procedures' "$name.sql")
            [System.IO.File]::WriteAllText($path, $block, $utf8NoBom)
            $counts.procedures++
        }
        'trigger' {
            $name = if ($name) { $name } else { 'trigger' }
            $path = Resolve-OutputPath (Join-Path 'triggers' "$name.sql")
            $functionName = $null
            if ($block -match '(?i)EXECUTE\s+(?:FUNCTION|PROCEDURE)\s+([a-zA-Z0-9_\.]+)') {
                $functionName = Get-CleanName($Matches[1])
            }
            if ($functionName -and $triggerFunctionBlocks.ContainsKey($functionName)) {
                $functionBlock = $triggerFunctionBlocks[$functionName]
                [System.IO.File]::WriteAllText($path, $functionBlock + "`r`n`r`n" + $block, $utf8NoBom)
                $triggerFunctionBlocks.Remove($functionName)
            }
            elseif ($functionName) {
                if (-not $triggerBlocks.ContainsKey($functionName)) { $triggerBlocks[$functionName] = @() }
                $triggerBlocks[$functionName] += @{ path = $path; content = $block }
            }
            else {
                [System.IO.File]::WriteAllText($path, $block, $utf8NoBom)
            }
            $counts.triggers++
        }
        'sequence owned by' {
            Append-Block 'update_sequences.sql' $block
            $counts.sequences++
        }
        default {
            if ($block -match '(?s)ALTER\s+TABLE\s+.+ALTER\s+COLUMN\s+.+SET\s+DEFAULT') {
                Append-Block 'sequences\sequence_defaults.sql' $block
                $counts.sequences++
                continue
            }
            if ($firstLine -match '^\s*--(\s*)?$') {
                continue
            }
            Write-Host "  [?] Sin clasificar: $firstLine" -ForegroundColor Yellow
            $counts.other++
        }
    }
}

# Flush any trigger-related blocks that could not be paired immediately.
foreach ($functionName in $triggerBlocks.Keys) {
    foreach ($entry in $triggerBlocks[$functionName]) {
        [System.IO.File]::WriteAllText($entry.path, $entry.content, $utf8NoBom)
    }
}
foreach ($functionName in $triggerFunctionBlocks.Keys) {
    $path = Resolve-OutputPath (Join-Path 'functions' "$functionName.sql")
    [System.IO.File]::WriteAllText($path, $triggerFunctionBlocks[$functionName], $utf8NoBom)
}

if (Test-Path $schemaFile) { Remove-Item $schemaFile -Force }

Write-Host "`nResumen de extracción:" -ForegroundColor Green
Write-Host "  Tablas:       $($counts.tables)"
Write-Host "  Funciones:    $($counts.functions)"
Write-Host "  Procedures:   $($counts.procedures)"
Write-Host "  Triggers:     $($counts.triggers)"
Write-Host "  Constraints:  $($counts.constraints)"
Write-Host "  Metadatos:    $($counts.metadata)"
Write-Host "  Secuencias:   $($counts.sequences)"
if ($counts.other -gt 0) { Write-Host "  Sin tipo:     $($counts.other) (Revisar manualmente)" -ForegroundColor Red }

$allBatPath = Join-Path $OutputDir 'all.bat'
$allBatText = @"
@echo off
setlocal enabledelayedexpansion
set "PGPASSWORD=$($connection.Password)"
set "PGUSER=$($connection.User)"
set "PGHOST=$($connection.Host)"
set "PGPORT=$($connection.Port)"
set "DBNAME=$($connection.Database)"

cd /d "%~dp0"

echo.
echo ============================================================
echo   Reiniciando esquema public para carga limpia
echo ============================================================
echo.
psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -c "DROP SCHEMA public CASCADE; CREATE SCHEMA public; GRANT ALL ON SCHEMA public TO %PGUSER%;"

echo.
echo ============================================================
echo   Ejecutando la carga del esquema y objetos
echo ============================================================
echo.
if exist ./migrations/metadata.sql psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./migrations/metadata.sql
if exist ./sequences/sequences.sql psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./sequences/sequences.sql
psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./tables/tablas.sql
if exist ./sequences/sequence_defaults.sql psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./sequences/sequence_defaults.sql

SET PGCLIENTENCODING=utf8

REM Cargar datos
for /f "delims=" %%F in ('dir /b /o:n data\*.sql 2^>nul') do (
    psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f "./data/%%F"
)

REM Constraints
if exist ./constraints/pk.sql psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./constraints/pk.sql
if exist ./constraints/uk.sql psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./constraints/uk.sql
if exist ./constraints/ix.sql psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./constraints/ix.sql
if exist ./constraints/fk.sql psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./constraints/fk.sql

REM Secuencias
if exist ./update_sequences.sql psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f ./update_sequences.sql

REM Functions
for /f "delims=" %%F in ('dir /b /o:n functions\utils\*.sql 2^>nul') do psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f "./functions/utils/%%F"
for /f "delims=" %%F in ('dir /b /o:n functions\*.sql 2^>nul') do psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f "./functions/%%F"
for /f "delims=" %%F in ('dir /b /o:n functions\maintenance\*.sql 2^>nul') do psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f "./functions/maintenance/%%F"

REM Procedures
for /f "delims=" %%F in ('dir /b /o:n procedures\*.sql 2^>nul') do psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f "./procedures/%%F"

REM Triggers
for /f "delims=" %%F in ('dir /b /o:n triggers\*.sql 2^>nul') do psql -U %PGUSER% -d %DBNAME% -h %PGHOST% -p %PGPORT% -f "./triggers/%%F"

echo.
echo ============================================================
echo   Carga finalizada
echo ============================================================
echo.
pause
"@

[System.IO.File]::WriteAllText($allBatPath, $allBatText, $utf8NoBom)
Write-Host "`nSe generó el archivo de carga automática: $allBatPath" -ForegroundColor Cyan
Write-Host "`nEstructura generada en: $OutputDir" -ForegroundColor Green
