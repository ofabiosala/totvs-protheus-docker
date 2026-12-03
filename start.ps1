<#
.SYNOPSIS
TOTVS PROTHEUS - AMBIENTE DOCKER (FULL STACK)
Compatibilidade: Windows (PowerShell 5.1+)
#>

$ErrorActionPreference = 'Stop'

# ========================================================
# CONFIGURAÇÃO INICIAL
# ========================================================

$PROJECT_ROOT = $PSScriptRoot
Set-Location -Path $PROJECT_ROOT

$SHARED_DIR = Join-Path $PROJECT_ROOT "shared"
$CONFIG_FILE = Join-Path $PROJECT_ROOT "config\download.json"
$ENV_FILE = Join-Path $PROJECT_ROOT ".env"
$ENV_EXAMPLE_FILE = Join-Path $PROJECT_ROOT ".env.example"

# Containers
$DB_CONTAINER = "tp-db"
$LICENSE_CONTAINER = "tp-licenseserver"
$DBACCESS_CONTAINER = "tp-dbaccess"
$APPSERVER_CONTAINER = "tp-appserver"
$SMARTVIEW_CONTAINER = "tp-smartview"

# Arquivos
$LICENSE_ARCHIVE = "LICENSE.TAR"
$DBACCESS_ARCHIVE = "DBACCESS.TAR"
$APPSERVER_ARCHIVE = "APPSERVER.TAR"
$SMARTVIEW_ARCHIVE = "SMART_VIEW.zip"

# Diretórios Alvo Internos
$LICENSE_TARGET = "/totvs/licenseserver"
$DBACCESS_TARGET = "/totvs/protheus/bin/dbaccess"
$APPSERVER_TARGET = "/totvs/protheus/bin/appserver"
$APO_TARGET = "/totvs/protheus/bin/apo"
$SMARTVIEW_TARGET = "/usr/sbin/smart-view"

# ========================================================
# INTERFACE E MENSAGENS
# ========================================================

function Show-Header([string]$Text) {
    Write-Host "`n========================================================" -ForegroundColor Cyan
    Write-Host "  $Text" -ForegroundColor Cyan
    Write-Host "========================================================`n" -ForegroundColor Cyan
}

function Show-Step([string]$Text) { Write-Host " [+] $Text" -ForegroundColor Yellow }
function Show-Success([string]$Text) { Write-Host " [OK] $Text" -ForegroundColor Green }
function Show-Fail([string]$Text) { Write-Host " [ERRO] $Text" -ForegroundColor Red }
function Show-Warning([string]$Text) { Write-Host " [!] $Text" -ForegroundColor DarkYellow }

function Die([string]$Text) {
    Show-Fail $Text
    exit 1
}

function Require-Command([string]$CommandName) {
    if (-not (Get-Command $CommandName -ErrorAction SilentlyContinue)) {
        Die "Comando '$CommandName' não encontrado. Certifique-se de que está instalado e no PATH."
    }
}

# Wrapper para execução de comandos dentro dos containers Docker
function Invoke-DockerCmd([string]$Container, [string[]]$CmdArgs) {
    & docker exec $Container $CmdArgs
    if ($LASTEXITCODE -ne 0) {
        Die "Falha ao executar comando no container '$Container': $($CmdArgs -join ' ')"
    }
}

# ========================================================
# 1. VALIDAÇÃO E CONFIGURAÇÃO INICIAL
# ========================================================
Clear-Host
Show-Header "TOTVS PROTHEUS - AMBIENTE DOCKER (FULL STACK)"

if ($IsWindows -eq $false -and [System.Environment]::OSVersion.Platform -ne "Win32NT") {
    Die "Este script foi portado exclusivamente para Windows."
}

Require-Command "docker"
Require-Command "tar"

Show-Step "Validando arquivo de configuração..."
if (-not (Test-Path $CONFIG_FILE)) { Die "Arquivo $CONFIG_FILE não encontrado." }

try {
    $ConfigData = Get-Content -Raw -Path $CONFIG_FILE -Encoding UTF8 | ConvertFrom-Json
    $DOWNLOAD_URL = $ConfigData.url.Trim()
    $EXPECTED_HASH = $ConfigData.sha256.Trim()
}
catch {
    Die "Falha ao ler o arquivo JSON de configuração."
}

if (-not $DOWNLOAD_URL -or $DOWNLOAD_URL -notmatch "^https?://") { Die "URL inválida no arquivo de configuração." }
if ($EXPECTED_HASH -notmatch "^[a-fA-F0-9]{64}$") { Die "O campo 'sha256' deve conter exatamente 64 caracteres hexadecimais." }
Show-Success "Arquivo de configuração validado."

if (-not (Test-Path $SHARED_DIR)) { New-Item -ItemType Directory -Path $SHARED_DIR -Force | Out-Null }
$FULL_ARCHIVE = Join-Path $SHARED_DIR "full.tar"

# ========================================================
# 2. DOWNLOAD E EXTRAÇÃO
# ========================================================
$DBACCESS_ARCHIVE_PATH = Join-Path $SHARED_DIR $DBACCESS_ARCHIVE
if (-not (Test-Path $DBACCESS_ARCHIVE_PATH)) {
    Show-Step "Baixando arquivo de dependências..."
    if (Test-Path $FULL_ARCHIVE) { Remove-Item $FULL_ARCHIVE -Force }
    
    try {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $DOWNLOAD_URL -OutFile $FULL_ARCHIVE -UseBasicParsing
        $ProgressPreference = 'Continue'
    }
    catch {
        Die "Falha no download via Invoke-WebRequest."
    }

    if (-not (Test-Path $FULL_ARCHIVE) -or (Get-Item $FULL_ARCHIVE).Length -eq 0) { Die "Arquivo baixado está vazio." }
    Show-Success "Download concluído."

    Show-Step "Validando hash SHA-256..."
    $ACTUAL_HASH = (Get-FileHash -Path $FULL_ARCHIVE -Algorithm SHA256).Hash
    if ($ACTUAL_HASH.ToLower() -ne $EXPECTED_HASH.ToLower()) {
        Remove-Item $FULL_ARCHIVE -Force
        Die "O hash não confere! Esperado: $EXPECTED_HASH | Recebido: $ACTUAL_HASH"
    }
    Show-Success "Hash validado."

    Show-Step "Extraindo dependências..."
    & tar -xf $FULL_ARCHIVE -C $SHARED_DIR
    if ($LASTEXITCODE -ne 0) { Die "Falha ao extrair TAR." }
    Remove-Item $FULL_ARCHIVE -Force
    Show-Success "Dependências extraídas."
}

# ========================================================
# 3. ESTRUTURA DE DIRETÓRIOS E SERVIÇOS
# ========================================================
Show-Step "Criando estrutura de diretórios e serviços..."

$DIRECTORIES = @(
    "config", "config/dbaccess",
    "docker/licenseserver", "docker/dbaccess",
    "docker/appserver/apo", "docker/smartview",
    "protheus_data/system", "protheus_data/systemload",
    "db/init", "db/backups"
)
foreach ($dir in $DIRECTORIES) {
    $fullDir = Join-Path $PROJECT_ROOT $dir
    if (-not (Test-Path $fullDir)) { New-Item -ItemType Directory -Path $fullDir -Force | Out-Null }
}

$FILES = @(
    "docker/licenseserver/appserver.ini",
    "docker/dbaccess/dbaccess.ini",
    "docker/appserver/appserver.ini",
    "config/dbaccess/odbc.ini",
    "config/dbaccess/odbcinst.ini"
)
foreach ($file in $FILES) {
    $fullFile = Join-Path $PROJECT_ROOT $file
    if (Test-Path -PathType Container $fullFile) { Remove-Item -Recurse -Force $fullFile }
    if (-not (Test-Path $fullFile)) { New-Item -ItemType File -Path $fullFile -Force | Out-Null }
}

# Criação de Serviços Systemd internos nos arquivos de config (com LF garantido)
$LicenseServiceContent = @"
[Unit]
Description=TOTVS License Server
[Service]
Type=simple
WorkingDirectory=/totvs/licenseserver/bin/appserver
ExecStart=/totvs/licenseserver/bin/appserver/appsrvlinux
Restart=on-failure
[Install]
WantedBy=multi-user.target
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "config/license-server.service") -Value ($LicenseServiceContent -replace "`r`n", "`n") -NoNewline -Encoding ASCII

$DbAccessServiceContent = @"
[Unit]
Description=TOTVS DBAccess
[Service]
Type=simple
WorkingDirectory=/totvs/protheus/bin/dbaccess
ExecStart=/totvs/protheus/bin/dbaccess/multi/dbaccess64
Restart=on-failure
[Install]
WantedBy=multi-user.target
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "config/dbaccess.service") -Value ($DbAccessServiceContent -replace "`r`n", "`n") -NoNewline -Encoding ASCII

$AppServerServiceContent = @"
[Unit]
Description=TOTVS AppServer
[Service]
Type=simple
WorkingDirectory=/totvs/protheus/bin/appserver
ExecStart=/totvs/protheus/bin/appserver/appsrvlinux
Restart=on-failure
[Install]
WantedBy=multi-user.target
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "config/appserver.service") -Value ($AppServerServiceContent -replace "`r`n", "`n") -NoNewline -Encoding ASCII

$SmartViewServiceContent = @"
[Unit]
Description=smart-view-agent
[Service]
Type=simple
WorkingDirectory=/usr/sbin/smart-view
ExecStart=/usr/sbin/smart-view/TReports.Agent --urls http://*:7019
[Install]
WantedBy=multi-user.target
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "config/smart-view-agent.service") -Value ($SmartViewServiceContent -replace "`r`n", "`n") -NoNewline -Encoding ASCII

$OdbcInstContent = @"
[PostgreSQL ANSI]
Description=PostgreSQL ODBC driver (ANSI version)
Driver=psqlodbc.so
Setup=libodbcpsqlS.so
Debug=0
CommLog=1
UsageCount=1

[PostgreSQL Unicode]
Description=PostgreSQL ODBC driver (Unicode version)
Driver=psqlodbcw.so
Setup=libodbcpsqlS.so
Debug=0
CommLog=1
UsageCount=1
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "config/dbaccess/odbcinst.ini") -Value ($OdbcInstContent -replace "`r`n", "`n") -NoNewline -Encoding ASCII

$DockerIgnoreContent = @"
shared/
*.tar
*.zip
.git/
.env
"@
Set-Content -Path (Join-Path $PROJECT_ROOT ".dockerignore") -Value ($DockerIgnoreContent -replace "`r`n", "`n") -NoNewline -Encoding ASCII

$GitIgnoreContent = @"
.env
/db/data/
/db/backups/
/shared/
*.tar
*.zip
/docker/licenseserver/*
!/docker/licenseserver/*.ini
/docker/dbaccess/*
!/docker/dbaccess/*.ini
/docker/appserver/*
!/docker/appserver/*.ini
!/docker/appserver/apo/
/docker/appserver/apo/*
!/docker/appserver/apo/*.rpo
/docker/smartview/*
!/docker/smartview/*.ini
"@
Set-Content -Path (Join-Path $PROJECT_ROOT ".gitignore") -Value ($GitIgnoreContent -replace "`r`n", "`n") -NoNewline -Encoding ASCII
Show-Success "Estrutura pronta."

# ========================================================
# 4. ARQUIVOS DE AMBIENTE (.ENV)
# ========================================================
Show-Step "Configurando arquivo de ambiente (.env)..."
if (-not (Test-Path $ENV_FILE)) {
    $EnvDefaultContent = @"
POSTGRES_DB=protheus
POSTGRES_USER=postgres
POSTGRES_PASSWORD=protheus_pwd
POSTGRES_PORT=5432
APPSERVER_PORT=1234
DBACCESS_PORT=7890
LICENSESERVER_PORT=5555
SHARED_DIR=./shared
TZ=America/Sao_Paulo
"@
    Set-Content -Path $ENV_FILE -Value $EnvDefaultContent -Encoding UTF8
    Copy-Item $ENV_FILE $ENV_EXAMPLE_FILE -Force
}

# Carregar variáveis do .env para o escopo do script
Get-Content $ENV_FILE | Where-Object { $_ -match '=' -and $_ -notmatch '^\s*#' } | ForEach-Object {
    $parts = $_.Split('=', 2)
    Set-Item -Path "env:$($parts[0].Trim())" -Value $parts[1].Trim()
}
Show-Success "Variáveis carregadas."

# ========================================================
# 5. DOCKER & DOCKER COMPOSE
# ========================================================
Show-Step "Subindo containers via Docker Compose..."

$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker info *> $null
$DockerStatus = $LASTEXITCODE

& docker compose version *> $null
$ComposeStatus = $LASTEXITCODE
$ErrorActionPreference = $OriginalPref

if ($DockerStatus -ne 0) { Die "Docker não acessível. Inicie o Docker Desktop." }
if ($ComposeStatus -ne 0) { Die "Docker Compose indisponível." }

$COMPOSE_FILE = ""
foreach ($c in @("docker-compose.yml", "compose.yaml", "compose.yml", "docker-compose.yaml")) {
    $path = Join-Path $PROJECT_ROOT $c
    if (Test-Path $path) { $COMPOSE_FILE = $path; break }
}
if (-not $COMPOSE_FILE) { Die "Arquivo Compose não encontrado." }

$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker pull postgres:16 *> $null
& docker pull oraclelinux:10 *> $null
& docker compose -f $COMPOSE_FILE up -d
$UpStatus = $LASTEXITCODE
$ErrorActionPreference = $OriginalPref

if ($UpStatus -ne 0) { Die "Falha ao iniciar containers." }
Show-Success "Containers inicializados."

Show-Step "Forçando fuso horário (America/Sao_Paulo) nos containers..."
$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
foreach ($container in @($DB_CONTAINER, $LICENSE_CONTAINER, $DBACCESS_CONTAINER, $APPSERVER_CONTAINER, $SMARTVIEW_CONTAINER)) {
    & docker exec -u root $container bash -c "ln -snf /usr/share/zoneinfo/America/Sao_Paulo /etc/localtime && echo 'America/Sao_Paulo' > /etc/timezone" *> $null
}
$ErrorActionPreference = $OriginalPref
Show-Success "Fuso horário atualizado."

# ========================================================
# 6. BANCO DE DADOS (POSTGRESQL 16)
# ========================================================
Show-Step "Configurando Banco de Dados PostgreSQL 16..."

$PG_BIN = "/usr/lib/postgresql/16/bin"
$PG_RESTORE = "$PG_BIN/pg_restore"
$PG_DUMP = "$PG_BIN/pg_dump"
$PSQL = "$PG_BIN/psql"

Write-Host "     Aguardando PostgreSQL..."

$db_ready = 0
$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
for ($i = 1; $i -le 30; $i++) {
    & docker exec -u postgres $DB_CONTAINER "$PG_BIN/pg_isready" -t 1 *> $null
    if ($LASTEXITCODE -eq 0) {
        $db_ready = 1
        break
    }
    Start-Sleep -Seconds 2
}
$ErrorActionPreference = $OriginalPref

if ($db_ready -ne 1) { Die "PostgreSQL offline." }

Show-Step "Verificando binários PostgreSQL 16..."
foreach ($binary in @("pg_restore", "pg_dump", "psql", "pg_isready")) {
    & docker exec $DB_CONTAINER test -x "$PG_BIN/$binary"
    if ($LASTEXITCODE -ne 0) { Die "Binário PostgreSQL 16 não encontrado: $binary" }
}
$PG_RESTORE_VERSION = (& docker exec $DB_CONTAINER "$PG_RESTORE" --version)
Write-Host "     $PG_RESTORE_VERSION"
Show-Success "Binários PostgreSQL 16 encontrados."

& docker exec $DB_CONTAINER bash -c "mkdir -p /postgres/pg_data/$env:POSTGRES_DB/data /postgres/pg_data/$env:POSTGRES_DB/index /postgres/pg_data/$env:POSTGRES_DB/backup"
& docker exec $DB_CONTAINER chown -R postgres:postgres /postgres

Show-Step "Configurando usuários e tablespaces..."
$SetupDbScript = @"
#!/bin/bash
set -e
PG_BIN="/usr/lib/postgresql/16/bin"
PSQL="`$PG_BIN/psql"

"`$PSQL" -d template1 -v ON_ERROR_STOP=1 -c "ALTER USER $env:POSTGRES_USER WITH PASSWORD '$env:POSTGRES_PASSWORD';"
"`$PSQL" -d template1 -tAc "SELECT 1 FROM pg_roles WHERE rolname='protheus'" | grep -q 1 || \
"`$PSQL" -d template1 -v ON_ERROR_STOP=1 -c "CREATE USER protheus WITH LOGIN NOSUPERUSER INHERIT CREATEDB NOCREATEROLE NOREPLICATION CONNECTION LIMIT -1 PASSWORD '$env:POSTGRES_PASSWORD';"

"`$PSQL" -d template1 -v ON_ERROR_STOP=1 -c "ALTER ROLE protheus WITH PASSWORD '$env:POSTGRES_PASSWORD';"

"`$PSQL" -d template1 -tAc "SELECT 1 FROM pg_tablespace WHERE spcname='${env:POSTGRES_DB}_data'" | grep -q 1 || \
"`$PSQL" -d template1 -v ON_ERROR_STOP=1 -c "CREATE TABLESPACE ${env:POSTGRES_DB}_data OWNER protheus LOCATION '/postgres/pg_data/${env:POSTGRES_DB}/data';"

"`$PSQL" -d template1 -tAc "SELECT 1 FROM pg_tablespace WHERE spcname='${env:POSTGRES_DB}_index'" | grep -q 1 || \
"`$PSQL" -d template1 -v ON_ERROR_STOP=1 -c "CREATE TABLESPACE ${env:POSTGRES_DB}_index OWNER protheus LOCATION '/postgres/pg_data/${env:POSTGRES_DB}/index';"

DB_READY=`("`$PSQL" -d template1 -tAc "SELECT 1 FROM pg_database WHERE datname='${env:POSTGRES_DB}' AND dattablespace = (SELECT oid FROM pg_tablespace WHERE spcname='${env:POSTGRES_DB}_data')")
if [[ "`$DB_READY" == "1" ]]; then
    echo "Banco já configurado."
else
    "`$PSQL" -d template1 -v ON_ERROR_STOP=1 -c "DROP DATABASE IF EXISTS ${env:POSTGRES_DB};"
    "`$PSQL" -d template1 -v ON_ERROR_STOP=1 -c "CREATE DATABASE ${env:POSTGRES_DB} WITH OWNER protheus TEMPLATE template0 ENCODING 'WIN1252' LC_COLLATE 'C' LC_CTYPE 'C' TABLESPACE ${env:POSTGRES_DB}_data CONNECTION LIMIT -1;"
fi
"@
$SetupDbScriptPath = Join-Path $SHARED_DIR "setup_db.sh"
Set-Content -Path $SetupDbScriptPath -Value ($SetupDbScript -replace "`r`n", "`n") -NoNewline -Encoding ASCII

& docker exec -u postgres $DB_CONTAINER bash /shared/setup_db.sh
if ($LASTEXITCODE -ne 0) { Die "Erro na configuração do banco." }
Remove-Item $SetupDbScriptPath -Force

Show-Success "Banco de dados configurado."

Show-Step "Localizando arquivo de backup..."
$DUMP_FILE = ""
$DUMP_TYPE = ""
if (Test-Path (Join-Path $PROJECT_ROOT "db/backups/custom_dump.tar")) {
    $DUMP_FILE = "/backups/custom_dump.tar"
    $DUMP_TYPE = "customizado"
}
elseif (Test-Path (Join-Path $SHARED_DIR "dump_protheus.tar")) {
    $DUMP_FILE = "/shared/dump_protheus.tar"
    $DUMP_TYPE = "padrão"
}

if (-not $DUMP_FILE) {
    Show-Warning "Nenhum dump encontrado. Base permanecerá vazia."
}
else {
    Write-Host "     Dump selecionado: $DUMP_FILE"
    Show-Step "Validando estrutura do arquivo TAR..."
    $TocListPath = Join-Path $SHARED_DIR "restore_toc.list"
    & docker exec -u postgres $DB_CONTAINER "$PG_RESTORE" --list "$DUMP_FILE" > $TocListPath
    if ($LASTEXITCODE -ne 0) { Die "Dump inválido ou incompatível." }
    
    $TOC_COUNT = (Select-String -Path $TocListPath -Pattern '^[0-9]+;').Count
    if ($TOC_COUNT -le 0) { Die "Dump sem objetos restauráveis." }
    Write-Host "     Objetos identificados no backup: $TOC_COUNT"
    Show-Success "Catálogo do backup validado."

    Show-Step "Restaurando banco com PostgreSQL 16..."
    $RestoreLog = Join-Path $SHARED_DIR "restore_protheus.log"

    $OriginalPref = $ErrorActionPreference
    $ErrorActionPreference = 'SilentlyContinue'
    & docker exec -u postgres $DB_CONTAINER "$PG_RESTORE" --verbose --exit-on-error --single-transaction --clean --if-exists --no-owner --no-privileges -U postgres -d "$env:POSTGRES_DB" "$DUMP_FILE" *> $RestoreLog
    $RestoreExitCode = $LASTEXITCODE
    $ErrorActionPreference = $OriginalPref

    if ($RestoreExitCode -eq 0) {
        Show-Success "Restauração executada sem erros."
        
        Show-Step "Ajustando propriedade dos objetos para o usuário protheus..."
        $AdjustOwnerScript = @"
#!/bin/bash
set -e
PG_BIN="/usr/lib/postgresql/16/bin"
"`$PG_BIN/psql" -d "$env:POSTGRES_DB" << 'EOF'
DO `$`$ 
DECLARE 
    r RECORD; 
BEGIN 
    FOR r IN (SELECT tablename FROM pg_tables WHERE schemaname = 'public') LOOP 
        EXECUTE 'ALTER TABLE public.' || quote_ident(r.tablename) || ' OWNER TO protheus;'; 
    END LOOP; 
    FOR r IN (SELECT sequencename FROM pg_sequences WHERE schemaname = 'public') LOOP 
        EXECUTE 'ALTER SEQUENCE public.' || quote_ident(r.sequencename) || ' OWNER TO protheus;'; 
    END LOOP;
    FOR r IN (SELECT viewname FROM pg_views WHERE schemaname = 'public') LOOP 
        EXECUTE 'ALTER VIEW public.' || quote_ident(r.viewname) || ' OWNER TO protheus;'; 
    END LOOP;
END `$`$;
EOF
"@
        $AdjustOwnerScriptPath = Join-Path $SHARED_DIR "adjust_owner.sh"
        Set-Content -Path $AdjustOwnerScriptPath -Value ($AdjustOwnerScript -replace "`r`n", "`n") -NoNewline -Encoding ASCII

        & docker exec -u postgres $DB_CONTAINER bash /shared/adjust_owner.sh
        if ($LASTEXITCODE -ne 0) { Die "Erro ao ajustar a propriedade dos objetos do banco." }
        Remove-Item $AdjustOwnerScriptPath -Force
        
        Show-Success "Propriedade dos objetos ajustada com sucesso."
    }
    else {
        Show-Fail "Falha durante a restauração."
        Show-Warning "Consulte: $RestoreLog"
        exit 1
    }

    # Validar estrutura restaurada
    Show-Step "Validando estrutura recuperada..."
    $TABLE_COUNT = (& docker exec -u postgres $DB_CONTAINER "$PSQL" -U postgres -d "$env:POSTGRES_DB" -Atc "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog', 'information_schema') AND table_type = 'BASE TABLE';").Trim()
    $SEQUENCE_COUNT = (& docker exec -u postgres $DB_CONTAINER "$PSQL" -U postgres -d "$env:POSTGRES_DB" -Atc "SELECT COUNT(*) FROM information_schema.sequences WHERE sequence_schema NOT IN ('pg_catalog', 'information_schema');").Trim()
    $FUNCTION_COUNT = (& docker exec -u postgres $DB_CONTAINER "$PSQL" -U postgres -d "$env:POSTGRES_DB" -Atc "SELECT COUNT(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname NOT IN ('pg_catalog', 'information_schema');").Trim()
    $INDEX_COUNT = (& docker exec -u postgres $DB_CONTAINER "$PSQL" -U postgres -d "$env:POSTGRES_DB" -Atc "SELECT COUNT(*) FROM pg_indexes WHERE schemaname NOT IN ('pg_catalog', 'information_schema');").Trim()

    Write-Host ""
    Write-Host "     ========================================"
    Write-Host "     VALIDACAO DO BANCO RESTAURADO"
    Write-Host "     ========================================"
    Write-Host "     Tabelas:     $TABLE_COUNT"
    Write-Host "     Sequences:   $SEQUENCE_COUNT"
    Write-Host "     Funcoes:     $FUNCTION_COUNT"
    Write-Host "     Indices:     $INDEX_COUNT"
    Write-Host "     ========================================`n"

    # Exportar estrutura restaurada para auditoria
    Show-Step "Gerando relatório da estrutura recuperada..."
    $EstruturaPath = Join-Path $SHARED_DIR "estrutura_restaurada.sql"
    & docker exec -u postgres $DB_CONTAINER "$PG_DUMP" -U postgres -d "$env:POSTGRES_DB" --schema-only --no-owner --no-privileges > $EstruturaPath
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $EstruturaPath) -or (Get-Item $EstruturaPath).Length -eq 0) {
        Die "Falha ao exportar estrutura restaurada."
    }
    Show-Success "Estrutura exportada para shared/estrutura_restaurada.sql"
    Show-Success "Dump $DUMP_TYPE restaurado e validado."
}

# ========================================================
# 7. LICENSE SERVER
# ========================================================
Show-Step "Configurando License Server (Nativo)..."
Invoke-DockerCmd $LICENSE_CONTAINER @("mkdir", "-p", $LICENSE_TARGET)
Invoke-DockerCmd $LICENSE_CONTAINER @("tar", "-xf", "/shared/$LICENSE_ARCHIVE", "-C", $LICENSE_TARGET)
Invoke-DockerCmd $LICENSE_CONTAINER @("chmod", "-R", "777", $LICENSE_TARGET)
Invoke-DockerCmd $LICENSE_CONTAINER @("mkdir", "-p", "/lib/x86_64-linux-gnu")

$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker exec $LICENSE_CONTAINER cp /totvs/licenseserver/bin/appserver/libbtmonitor.so /lib/x86_64-linux-gnu/ *> $null
$ErrorActionPreference = $OriginalPref

$LicenseIni = @"
[ENVIRONMENT]
SourcePath=/totvs/licenseserver/data/apo
RootPath=/totvs/licenseserver/data/
StartPath=/system/
RpoDb=SQLite
RpoLanguage=PORTUGUESE
RpoVersion=120
LocalFiles=SQLite
DBDataBase=SQLite
DBAlias=SYSTEM
DBServer=localhost
startSysInDB=1
TOPMemoMega=1
RPOCustom=/totvs/licenseserver/bin/appserver/custom.rpo

[DRIVERS]
Active=TCP
MultiProtocolPortSecure=0
MultiProtocolPort=0

[TCP]
TYPE=TCPIP
Port=2234

[LICENSESERVER]
Enable=1
Port=$env:LICENSESERVER_PORT
ShowStatus=0
EnableNumber=1
LicenseFile=lsinitialize.inf
IPCGOTIMEOUT=45000
IPCRETURNTIMEOUT=90000
NUMBERVAL=1
AUTOSAVENUMBER=1
STATELESSREUSECONN=60

[LICENSECLIENT]
Server=LOCALHOST
Port=$env:LICENSESERVER_PORT
Enable=1
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "docker/licenseserver/appserver.ini") -Value ($LicenseIni -replace "`r`n", "`n") -NoNewline -Encoding ASCII

Invoke-DockerCmd $LICENSE_CONTAINER @("systemctl", "daemon-reload")
Invoke-DockerCmd $LICENSE_CONTAINER @("systemctl", "enable", "license-server")
Invoke-DockerCmd $LICENSE_CONTAINER @("systemctl", "start", "license-server")
Start-Sleep -Seconds 10
Show-Success "License Server rodando."

# ========================================================
# 8. DBACCESS
# ========================================================
Show-Step "Configurando DBAccess e ODBC..."
Invoke-DockerCmd $DBACCESS_CONTAINER @("mkdir", "-p", $DBACCESS_TARGET)
Invoke-DockerCmd $DBACCESS_CONTAINER @("tar", "-xf", "/shared/$DBACCESS_ARCHIVE", "-C", $DBACCESS_TARGET)
Invoke-DockerCmd $DBACCESS_CONTAINER @("chmod", "-R", "777", $DBACCESS_TARGET)

$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker exec $DBACCESS_CONTAINER bash -c "command -v dnf >/dev/null && dnf install -y unixODBC postgresql-odbc postgresql >/dev/null 2>&1 || microdnf install -y unixODBC postgresql-odbc postgresql >/dev/null 2>&1"
$ErrorActionPreference = $OriginalPref

$OdbcIni = @"
[$env:POSTGRES_DB]
Description=PostgreSQL
Driver=PostgreSQL ANSI
Trace=Yes
TraceFile=/tmp/psqlodbc_$env:POSTGRES_DB.log
Servername=tp-db
Database=$env:POSTGRES_DB
UserName=protheus
Password=$env:POSTGRES_PASSWORD
Port=5432
ReadOnly=No
RowVersioning=No
ShowSystemTables=No
ShowOidColumn=No
FakeOidIndex=No
ConnSettings=
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "config/dbaccess/odbc.ini") -Value ($OdbcIni -replace "`r`n", "`n") -NoNewline -Encoding ASCII

$DbAccessIni = @"
[General]
InstallPath=/totvs/protheus/bin/dbaccess
ODBC30=1
Port=$env:DBACCESS_PORT
ThreadInfo=0
LogFull=0
GlbPRofiler=0
ThreadMin=200
ThreadMax=10000
ThreadInc=100
ConsoleMaxSize=100000000
maxStringSize=100
LicenseServer=
LicensePort=0

[POSTGRES]
environments=$env:POSTGRES_DB
clientlibrary=TO_BE_REPLACED_BY_BASH
CodePage=WIN1252

[POSTGRES/$env:POSTGRES_DB]
user=protheus
password=$env:POSTGRES_PASSWORD
TableSpace=${env:POSTGRES_DB}_data
IndexSpace=${env:POSTGRES_DB}_index
Disable=0
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "docker/dbaccess/dbaccess.ini") -Value ($DbAccessIni -replace "`r`n", "`n") -NoNewline -Encoding ASCII

& docker exec $DBACCESS_CONTAINER cp /totvs/config/odbcinst.ini /etc/odbcinst.ini
& docker exec $DBACCESS_CONTAINER cp /totvs/config/odbc.ini /etc/odbc.ini

$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker exec $DBACCESS_CONTAINER odbcinst -i -d -f /etc/odbcinst.ini *> $null
& docker exec $DBACCESS_CONTAINER odbcinst -i -s -l -f /etc/odbc.ini *> $null
$ErrorActionPreference = $OriginalPref

$FixOdbcScript = @"
#!/bin/bash
INI_FILE="/totvs/protheus/bin/dbaccess/multi/dbaccess.ini"
ODBC_PATH=`$(find /usr -name "psqlodbc.so" | head -n 1)
[ -z "`$ODBC_PATH" ] && ODBC_PATH=`$(find /usr -name "psqlodbcw.so" | head -n 1)
if [ -n "`$ODBC_PATH" ]; then
    sed "s|^clientlibrary=.*|clientlibrary=`$ODBC_PATH|g" "`$INI_FILE" > /tmp/dbaccess.ini.tmp
    cat /tmp/dbaccess.ini.tmp > "`$INI_FILE"
    rm -f /tmp/dbaccess.ini.tmp
fi
"@
$FixOdbcScriptPath = Join-Path $SHARED_DIR "fix_odbc.sh"
Set-Content -Path $FixOdbcScriptPath -Value ($FixOdbcScript -replace "`r`n", "`n") -NoNewline -Encoding ASCII

& docker exec $DBACCESS_CONTAINER bash /shared/fix_odbc.sh
Remove-Item $FixOdbcScriptPath -Force

$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker exec $DBACCESS_CONTAINER isql -v "$env:POSTGRES_DB" *> $null
$IsqlStatus = $LASTEXITCODE
$ErrorActionPreference = $OriginalPref
if ($IsqlStatus -ne 0) { Die "Erro na conexão ISQL nativa." }

Invoke-DockerCmd $DBACCESS_CONTAINER @("systemctl", "daemon-reload")
Invoke-DockerCmd $DBACCESS_CONTAINER @("systemctl", "enable", "dbaccess")
Invoke-DockerCmd $DBACCESS_CONTAINER @("systemctl", "start", "dbaccess")
Start-Sleep -Seconds 3
Show-Success "DBAccess rodando."

# ========================================================
# 9. APPSERVER
# ========================================================
Show-Step "Configurando AppServer e RPO..."
Invoke-DockerCmd $APPSERVER_CONTAINER @("mkdir", "-p", $APPSERVER_TARGET, $APO_TARGET, "/totvs/protheus/bin/log")
Invoke-DockerCmd $APPSERVER_CONTAINER @("tar", "-xf", "/shared/$APPSERVER_ARCHIVE", "-C", $APPSERVER_TARGET)
& docker exec $APPSERVER_CONTAINER cp "/shared/tttm120.rpo" "$APO_TARGET/"
& docker exec $APPSERVER_CONTAINER cp "/shared/custom.rpo" "$APO_TARGET/"
Invoke-DockerCmd $APPSERVER_CONTAINER @("chmod", "-R", "777", $APPSERVER_TARGET)

$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker exec $APPSERVER_CONTAINER bash -c "command -v unzip >/dev/null || dnf install -y unzip >/dev/null 2>&1 || microdnf install -y unzip >/dev/null 2>&1"
& docker exec $APPSERVER_CONTAINER bash -c "[ -f /shared/HELPS.ZIP ] && unzip -qo /shared/HELPS.ZIP -d /totvs/protheus_data/systemload || true"
& docker exec $APPSERVER_CONTAINER bash -c "[ -f /shared/DICIONARIOS.ZIP ] && unzip -qo /shared/DICIONARIOS.ZIP -d /totvs/protheus_data/systemload || true"
& docker exec $APPSERVER_CONTAINER bash -c "[ -f /shared/MENUS.ZIP ] && unzip -qo /shared/MENUS.ZIP -d /totvs/protheus_data/system || true"
& docker exec $APPSERVER_CONTAINER bash -c "[ -f /shared/WEBAPP.TAR ] && tar -xf /shared/WEBAPP.TAR -C /totvs/protheus/bin/appserver || true"
& docker exec $APPSERVER_CONTAINER bash -c "[ -f /shared/WEBAPP.ZIP ] && unzip -qo /shared/WEBAPP.ZIP -d /totvs/protheus/bin/appserver || true"
$ErrorActionPreference = $OriginalPref

$AppServerIni = @"
[environment]
SourcePath=/totvs/protheus/bin/apo
RPOCustom=/totvs/protheus/bin/apo/custom.rpo
RootPath=/totvs/protheus_data
StartPath=/system/
RpoDb=top
RpoLanguage=Portuguese
RpoVersion=120
LocalFiles=CTREE
Trace=0
localdbextension=.dtc
TopMemoMega=1
PictFormat=DEFAULT
RegionalLanguage=BRA
SpecialKey=environment
StartSysInDB=1

[DBAccess]
DataBase=postgres
Server=$DBACCESS_CONTAINER
ALIAS=$env:POSTGRES_DB
PROTHEUSONLY=0

[General]
CONSOLELOG=1
CONSOLEFILE=/totvs/protheus/bin/appserver/appserver.log
InstallPath=/totvs/
CanAcceptFSRemote=1
App_Environment=environment

[Drivers]
ACTIVE=TCP
MultiProtocolPort=1

[TCP]
TYPE=TCPIP
PORT=$env:APPSERVER_PORT

[LICENSECLIENT]
SERVER=$LICENSE_CONTAINER
PORT=$env:LICENSESERVER_PORT

[WEBAPP]
PORT=1235
"@
Set-Content -Path (Join-Path $PROJECT_ROOT "docker/appserver/appserver.ini") -Value ($AppServerIni -replace "`r`n", "`n") -NoNewline -Encoding ASCII

Invoke-DockerCmd $APPSERVER_CONTAINER @("systemctl", "daemon-reload")
Invoke-DockerCmd $APPSERVER_CONTAINER @("systemctl", "enable", "appserver")
Invoke-DockerCmd $APPSERVER_CONTAINER @("systemctl", "start", "appserver")
Start-Sleep -Seconds 3
Show-Success "AppServer configurado."

# ========================================================
# 10. SMART VIEW
# ========================================================
Show-Step "Configurando Smart View..."
$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker exec $SMARTVIEW_CONTAINER bash -c "dnf install -y unzip libicu krb5-libs zlib openssl-libs >/dev/null 2>&1 || true"
$ErrorActionPreference = $OriginalPref

Invoke-DockerCmd $SMARTVIEW_CONTAINER @("mkdir", "-p", $SMARTVIEW_TARGET)

$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'
& docker exec $SMARTVIEW_CONTAINER bash -c "unzip -qo /shared/$SMARTVIEW_ARCHIVE -d $SMARTVIEW_TARGET || true"
& docker exec $SMARTVIEW_CONTAINER bash -c "chmod +x $SMARTVIEW_TARGET/TReports.Agent || true"
$ErrorActionPreference = $OriginalPref

Invoke-DockerCmd $SMARTVIEW_CONTAINER @("systemctl", "daemon-reload")
Invoke-DockerCmd $SMARTVIEW_CONTAINER @("systemctl", "enable", "smart-view-agent")
Invoke-DockerCmd $SMARTVIEW_CONTAINER @("systemctl", "start", "smart-view-agent")
Show-Success "Smart View rodando."

# ========================================================
# CONCLUSÃO
# ========================================================
Show-Header "STATUS FINAL"
& docker compose -f $COMPOSE_FILE ps
Write-Host ""

$DASHBOARD_URL = "http://localhost:3000"
Show-Step "Aguardando Dashboard Web..."
$READY = 0
for ($i = 1; $i -le 15; $i++) {
    try {
        $resp = Invoke-WebRequest -Uri $DASHBOARD_URL -UseBasicParsing -ErrorAction Stop
        if ($resp.StatusCode -eq 200) { $READY = 1; break }
    }
    catch {}
    Start-Sleep -Seconds 1
}

if ($READY -eq 1) {
    Show-Success "Dashboard disponível em $DASHBOARD_URL"
    try { Start-Process $DASHBOARD_URL } catch {}
}
else {
    Show-Warning "Dashboard offline ou indisponível no momento."
}

Show-Header "PROCESSO CONCLUÍDO COM SUCESSO"