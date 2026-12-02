<#
.SYNOPSIS
TOTVS PROTHEUS - AMBIENTE DOCKER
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

# Fallback para variáveis de ambiente, equivalente a ${VAR:-default}
$DBACCESS_CONTAINER = if ($env:DBACCESS_CONTAINER) { $env:DBACCESS_CONTAINER } else { "tp-dbaccess" }
$APPSERVER_CONTAINER = if ($env:APPSERVER_CONTAINER) { $env:APPSERVER_CONTAINER } else { "tp-appserver" }

$DBACCESS_ARCHIVE = if ($env:DBACCESS_ARCHIVE) { $env:DBACCESS_ARCHIVE } else { "DBACCESS.TAR" }
$APPSERVER_ARCHIVE = if ($env:APPSERVER_ARCHIVE) { $env:APPSERVER_ARCHIVE } else { "APPSERVER.TAR" }
$RPO_ARCHIVE = if ($env:RPO_ARCHIVE) { $env:RPO_ARCHIVE } else { "REPOSITORIO.RPO" }

# Caminhos internos (dentro do container Linux)
$DBACCESS_TARGET = "/totvs/protheus/bin/dbaccess"
$APPSERVER_TARGET = "/totvs/protheus/bin/appserver"
$APO_TARGET = "/totvs/protheus/bin/apo"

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

# Wrapper seguro para Comandos do Docker Exec
function Invoke-DockerCmd([string]$Container, [string[]]$ArgsList) {
    & docker exec $Container $ArgsList
    if ($LASTEXITCODE -ne 0) { 
        Die "Falha ao executar comando no container '$Container': $ArgsList" 
    }
}

# ========================================================
# 1. VALIDAR AMBIENTE E CONFIGURAÇÃO
# ========================================================

Show-Header "TOTVS PROTHEUS - AMBIENTE DOCKER"

Show-Step "Verificando sistema operacional..."
if ($IsWindows -eq $false -and [System.Environment]::OSVersion.Platform -ne "Win32NT") {
    Die "Este script foi portado exclusivamente para Windows."
}
Show-Success "Sistema operacional compatível: Windows."

Require-Command "docker"
Require-Command "tar" # O tar.exe é nativo a partir do Windows 10 (Build 17063)

Show-Step "Validando arquivo de configuração..."
if (-not (Test-Path $CONFIG_FILE)) { Die "Arquivo de configuração não encontrado: $CONFIG_FILE" }

try {
    # Leitura nativa do JSON via PowerShell (substitui o script Python)
    $ConfigData = Get-Content -Raw -Path $CONFIG_FILE -Encoding UTF8 | ConvertFrom-Json
    $DOWNLOAD_URL = $ConfigData.url.Trim()
    $EXPECTED_HASH = $ConfigData.sha256.Trim()
} catch {
    Die "Falha ao ler o arquivo JSON de configuração."
}

if (-not $DOWNLOAD_URL) { Die "O campo 'url' está ausente em config\download.json." }
if ($DOWNLOAD_URL -notmatch "^https?://") { Die "A URL deve começar com http:// ou https://." }
if ($EXPECTED_HASH -notmatch "^[a-fA-F0-9]{64}$") { Die "O campo 'sha256' deve conter exatamente 64 caracteres hexadecimais." }

Show-Success "Arquivo de configuração validado."

# ========================================================
# 2. CRIAR DIRETÓRIO COMPARTILHADO
# ========================================================

Show-Step "Preparando diretório compartilhado..."
if (-not (Test-Path $SHARED_DIR)) { New-Item -ItemType Directory -Path $SHARED_DIR -Force | Out-Null }
$FULL_ARCHIVE = Join-Path $SHARED_DIR "full.tar"

# ========================================================
# 3. BAIXAR DEPENDÊNCIAS
# ========================================================

Show-Step "Baixando arquivo de dependências..."
if (Test-Path $FULL_ARCHIVE) { Remove-Item $FULL_ARCHIVE -Force }

try {
    $ProgressPreference = 'SilentlyContinue' # Evita lentidão na UI da barra de progresso no PS5
    Invoke-WebRequest -Uri $DOWNLOAD_URL -OutFile $FULL_ARCHIVE -UseBasicParsing
    $ProgressPreference = 'Continue'
    Show-Success "Download concluído."
} catch {
    Die "Falha ao baixar o arquivo. Verifique a sua conexão ou URL."
}

# ========================================================
# 4. VALIDAR HASH SHA-256
# ========================================================

Show-Step "Validando hash SHA-256..."
$ACTUAL_HASH = (Get-FileHash -Path $FULL_ARCHIVE -Algorithm SHA256).Hash

if ($ACTUAL_HASH -ne $EXPECTED_HASH) { # -ne é case-insensitive por natureza no PowerShell
    Show-Fail "O hash SHA-256 do arquivo não confere."
    Write-Host "     Esperado: $EXPECTED_HASH" -ForegroundColor Red
    Write-Host "     Recebido: $ACTUAL_HASH" -ForegroundColor Red
    Remove-Item $FULL_ARCHIVE -Force -ErrorAction SilentlyContinue
    exit 1
}
Show-Success "Hash SHA-256 validado com sucesso."

# ========================================================
# 5. EXTRAIR ARQUIVO TAR
# ========================================================

Show-Step "Extraindo dependências em '$SHARED_DIR'..."
& tar -xf $FULL_ARCHIVE -C $SHARED_DIR
if ($LASTEXITCODE -ne 0) { Die "Falha ao extrair o arquivo TAR. O arquivo pode estar corrompido." }
Remove-Item $FULL_ARCHIVE -Force
Show-Success "Dependências extraídas."

# ========================================================
# 6. CRIAR ESTRUTURA DE DIRETÓRIOS E ARQUIVOS
# ========================================================

Show-Step "Criando estrutura de diretórios..."
$DIRECTORIES = @(
    "docker\appserver", "docker\appserver\apo", "docker\dbaccess",
    "docker\licenseserver", "protheus_data\system", "protheus_data\data",
    "db\init", "db\backups"
)

foreach ($dir in $DIRECTORIES) {
    $fullDirPath = Join-Path $PROJECT_ROOT $dir
    if (-not (Test-Path $fullDirPath)) { New-Item -ItemType Directory -Path $fullDirPath -Force | Out-Null }
}

$FILES = @("docker\appserver\appserver.ini", "docker\dbaccess\dbaccess.ini", "docker\licenseserver\appserver.ini")
foreach ($file in $FILES) {
    $fullFilePath = Join-Path $PROJECT_ROOT $file
    if (-not (Test-Path $fullFilePath)) { New-Item -ItemType File -Path $fullFilePath -Force | Out-Null }
}

$DOCKERIGNORE = Join-Path $PROJECT_ROOT ".dockerignore"
if (-not (Test-Path $DOCKERIGNORE)) {
    $IgnoreContent = "shared/`n*.tar`n.git/`n.env`n"
    Set-Content -Path $DOCKERIGNORE -Value $IgnoreContent -Encoding UTF8
}
Show-Success "Estrutura de diretórios pronta."

# ========================================================
# 7. CRIAR ARQUIVOS DE AMBIENTE
# ========================================================

Show-Step "Verificando arquivos de ambiente (.env)..."
$EnvContent = @"
POSTGRES_DB=protheus
POSTGRES_USER=postgres
POSTGRES_PASSWORD=protheus_pwd
POSTGRES_PORT=5432
APPSERVER_PORT=1234
DBACCESS_PORT=7890
LICENSESERVER_PORT=5555
SHARED_DIR=./shared
"@

foreach ($envPath in @($ENV_EXAMPLE_FILE, $ENV_FILE)) {
    if (-not (Test-Path $envPath)) {
        Set-Content -Path $envPath -Value $EnvContent -Encoding UTF8
        Show-Success "Arquivo criado: $(Split-Path $envPath -Leaf)"
    } else {
        Show-Success "Arquivo existente preservado: $(Split-Path $envPath -Leaf)"
    }
}

# ========================================================
# 8. VALIDAR DOCKER E DOCKER COMPOSE
# ========================================================

Show-Step "Verificando Docker..."

# Suspende a interrupção de erros temporariamente para ignorar os avisos inofensivos do Docker (stderr)
$OriginalPref = $ErrorActionPreference
$ErrorActionPreference = 'SilentlyContinue'

& docker info > $null 2>&1
$DockerStatus = $LASTEXITCODE

& docker compose version > $null 2>&1
$ComposeStatus = $LASTEXITCODE

# Restaura a proteção do script
$ErrorActionPreference = $OriginalPref

if ($DockerStatus -ne 0) { Die "Docker não está acessível. Inicie o Docker Desktop/Engine." }
if ($ComposeStatus -ne 0) { Die "O plugin Docker Compose não está disponível." }

Show-Success "Docker e Docker Compose estão disponíveis."

# ========================================================
# 9. LOCALIZAR ARQUIVO DOCKER COMPOSE
# ========================================================

Show-Step "Localizando configuração Docker Compose..."
$COMPOSE_CANDIDATES = @("docker-compose.yml", "compose.yaml", "compose.yml", "docker-compose.yaml")
$COMPOSE_FILE = $null

foreach ($candidate in $COMPOSE_CANDIDATES) {
    $candidatePath = Join-Path $PROJECT_ROOT $candidate
    if (Test-Path $candidatePath) {
        $COMPOSE_FILE = $candidatePath
        break
    }
}
if (-not $COMPOSE_FILE) { Die "Nenhum arquivo Docker Compose foi encontrado na raiz do projeto." }

& docker compose -f $COMPOSE_FILE config --quiet
if ($LASTEXITCODE -ne 0) { Die "A configuração Docker Compose possui erros. Verifique o YAML e o .env." }
Show-Success "Configuração Docker Compose validada."

# ========================================================
# 10. BAIXAR IMAGENS DOCKER
# ========================================================

Show-Step "Atualizando imagens Docker..."
& docker pull postgres:16
if ($LASTEXITCODE -ne 0) { Die "Falha ao baixar a imagem postgres:16." }

& docker pull oraclelinux:10
if ($LASTEXITCODE -ne 0) { Die "Falha ao baixar a imagem oraclelinux:10." }
Show-Success "Imagens atualizadas."

# ========================================================
# 11. INICIALIZAR CONTAINERS
# ========================================================

Show-Step "Inicializando containers via Docker Compose..."
& docker compose -f $COMPOSE_FILE up -d
if ($LASTEXITCODE -ne 0) {
    & docker compose -f $COMPOSE_FILE logs --tail=100
    Die "Falha ao inicializar os containers."
}
Show-Success "Ambiente inicializado."

# ========================================================
# 12. VALIDAR ARQUIVOS DE BINÁRIOS
# ========================================================

Show-Step "Validando arquivos do DBAccess e AppServer..."
$DBACCESS_ARCHIVE_PATH = Join-Path $SHARED_DIR $DBACCESS_ARCHIVE
$APPSERVER_ARCHIVE_PATH = Join-Path $SHARED_DIR $APPSERVER_ARCHIVE
$RPO_ARCHIVE_PATH = Join-Path $SHARED_DIR $RPO_ARCHIVE

foreach ($archive in @($DBACCESS_ARCHIVE_PATH, $APPSERVER_ARCHIVE_PATH, $RPO_ARCHIVE_PATH)) {
    if (-not (Test-Path $archive)) { Die "Arquivo necessário não encontrado em \shared: $(Split-Path $archive -Leaf)" }
}
Show-Success "Arquivos de binários encontrados."

# ========================================================
# 13. CONFIGURAR BINÁRIOS DO DBACCESS
# ========================================================

Show-Step "Configurando binários do DBAccess..."
Invoke-DockerCmd $DBACCESS_CONTAINER @("mkdir", "-p", $DBACCESS_TARGET)
Invoke-DockerCmd $DBACCESS_CONTAINER @("tar", "-xf", "/shared/$DBACCESS_ARCHIVE", "-C", $DBACCESS_TARGET)
Invoke-DockerCmd $DBACCESS_CONTAINER @("chmod", "-R", "+x", $DBACCESS_TARGET)
Show-Success "Binários do DBAccess configurados."

# ========================================================
# 14. CONFIGURAR BINÁRIOS E RPO DO APPSERVER
# ========================================================

Show-Step "Configurando binários e RPO do AppServer..."
Invoke-DockerCmd $APPSERVER_CONTAINER @("mkdir", "-p", $APPSERVER_TARGET, $APO_TARGET)
Invoke-DockerCmd $APPSERVER_CONTAINER @("tar", "-xf", "/shared/$APPSERVER_ARCHIVE", "-C", $APPSERVER_TARGET)
Invoke-DockerCmd $APPSERVER_CONTAINER @("cp", "/shared/$RPO_ARCHIVE", "$APO_TARGET/tttm120.rpo")
Invoke-DockerCmd $APPSERVER_CONTAINER @("touch", "$APO_TARGET/custom.rpo")
Invoke-DockerCmd $APPSERVER_CONTAINER @("chmod", "-R", "+x", $APPSERVER_TARGET)
Show-Success "Binários e RPOs do AppServer configurados."

# ========================================================
# 15. STATUS DOS CONTAINERS
# ========================================================

Show-Header "STATUS DOS CONTAINERS"
& docker compose -f $COMPOSE_FILE ps
if ($LASTEXITCODE -ne 0) { Die "Não foi possível consultar o status dos containers." }

# ========================================================
# 16. INICIALIZAR DASHBOARD WEB
# ========================================================

Show-Header "INICIALIZANDO DASHBOARD DE GERENCIAMENTO"

$DASHBOARD_URL = "http://localhost:3000"
Show-Step "Aguardando resposta do Dashboard Web..."

$READY = $false
for ($i = 1; $i -le 15; $i++) {
    try {
        $Response = Invoke-WebRequest -Uri $DASHBOARD_URL -UseBasicParsing -ErrorAction Stop
        if ($Response.StatusCode -eq 200) {
            $READY = $true
            break
        }
    } catch { }
    Start-Sleep -Seconds 1
}

if ($READY) {
    Show-Success "Dashboard disponível em $DASHBOARD_URL"
    Start-Process $DASHBOARD_URL # Abre o navegador padrão do Windows nativamente
} else {
    Show-Warning "O dashboard não respondeu a tempo em $DASHBOARD_URL."
    Show-Warning "Verifique os logs do container com: docker compose logs tp-dashboard"
}

# ========================================================
# CONCLUSÃO
# ========================================================

Show-Header "PROCESSO CONCLUÍDO"
Show-Success "Script finalizado com sucesso."