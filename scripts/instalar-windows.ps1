# Instala SIE completo en una PC con Windows 10/11 que funciona como servidor de la escuela.
# Correr en PowerShell COMO ADMINISTRADOR. Se puede volver a correr: lo que ya esta hecho se saltea
# (y sirve para actualizar el sistema a la ultima version).
#
# Deja: Git, Node.js, MariaDB, Caddy y NSSM instalados; el codigo en C:\sie; la configuracion,
# logs y backups en C:\sie-datos; el backend y Caddy como servicios de Windows; la pagina en
# http://localhost (puerto 80) y un backup diario de la base a las 2 AM.

#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Codigo = 'C:\sie'
$Datos = 'C:\sie-datos'
$Repo = 'https://github.com/joaquinmuzzi/SIE.git'

function Paso($texto) { Write-Host "`n==> $texto" -ForegroundColor Cyan }
function Aviso($texto) { Write-Host "    $texto" -ForegroundColor Yellow }
function Refrescar-Path {
  $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}
# Corre un programa externo y frena el script si falla (funcion simple: pasa -u, -e, etc. tal cual)
function Ejecutar {
  $programa = $args[0]
  $resto = @($args | Select-Object -Skip 1)
  & $programa @resto
  if ($LASTEXITCODE -ne 0) { throw "Fallo: $programa $($resto -join ' ') (codigo $LASTEXITCODE)" }
}
function Instalado($id) {
  winget list -e --id $id --accept-source-agreements *> $null
  return ($LASTEXITCODE -eq 0)
}
function Instalar($id, $override) {
  if (Instalado $id) { Write-Host "    $id ya esta instalado"; return }
  Write-Host "    Instalando $id..."
  $opciones = @('install', '-e', '--id', $id, '--silent', '--accept-package-agreements', '--accept-source-agreements')
  if ($override) { $opciones += @('--override', $override) }
  & winget @opciones
  if (-not (Instalado $id)) { throw "No se pudo instalar $id" }
}
function Clave-Aleatoria($largo = 24) {
  $chars = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
  -join (1..$largo | ForEach-Object { $chars | Get-Random })
}
function Escribir-Archivo($ruta, $contenido) {
  # UTF-8 sin BOM: dotenv y Caddy no leen bien el BOM
  [IO.File]::WriteAllText($ruta, $contenido, (New-Object Text.UTF8Encoding $false))
}
function Proteger($ruta) {
  # Solo Administradores y SYSTEM pueden leerlo (tiene contrasenas)
  icacls $ruta /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F' | Out-Null
}
function Servicio($nombre, $programa, $argumentos, $carpeta) {
  $nssm = Join-Path $Datos 'bin\nssm.exe'
  if (-not (Get-Service $nombre -ErrorAction SilentlyContinue)) {
    Ejecutar $nssm install $nombre $programa @argumentos
  } else {
    Stop-Service $nombre -ErrorAction SilentlyContinue
    Ejecutar $nssm set $nombre Application $programa
    Ejecutar $nssm set $nombre AppParameters ($argumentos -join ' ')
  }
  Ejecutar $nssm set $nombre AppDirectory $carpeta
  Ejecutar $nssm set $nombre AppStdout (Join-Path $Datos "logs\$nombre.log")
  Ejecutar $nssm set $nombre AppStderr (Join-Path $Datos "logs\$nombre.log")
  Ejecutar $nssm set $nombre AppRotateFiles 1
  Ejecutar $nssm set $nombre AppRotateBytes 5000000
  Ejecutar $nssm set $nombre Start SERVICE_AUTO_START
  Start-Service $nombre
}

Write-Host 'Instalacion de SIE - Sistema de Informes Escolares' -ForegroundColor Green
New-Item -ItemType Directory -Force $Datos, "$Datos\bin", "$Datos\logs", "$Datos\backups" | Out-Null
Proteger $Datos

# ---- Contrasenas: se generan la primera vez y se guardan en C:\sie-datos\credenciales.txt
$archivoClaves = Join-Path $Datos 'credenciales.txt'
$claves = @{}
if (Test-Path $archivoClaves) {
  Get-Content $archivoClaves | Where-Object { $_ -match '^(\w+)=(.*)$' } | ForEach-Object { $claves[$Matches[1]] = $Matches[2] }
}
$mariadbYaEstaba = Instalado 'MariaDB.Server'
if (-not $claves.ROOT) {
  if ($mariadbYaEstaba) {
    $seg = Read-Host 'MariaDB ya estaba instalado. Escribi la contrasena de root de MariaDB' -AsSecureString
    $claves.ROOT = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($seg))
  } else {
    $claves.ROOT = Clave-Aleatoria
  }
}
if (-not $claves.SIE) { $claves.SIE = Clave-Aleatoria }
if (-not $claves.JWT) { $claves.JWT = Clave-Aleatoria 64 }
Escribir-Archivo $archivoClaves "# Contrasenas de SIE. No compartir.`r`nROOT=$($claves.ROOT)`r`nSIE=$($claves.SIE)`r`nJWT=$($claves.JWT)`r`n"
Proteger $archivoClaves

# ---- 1. Programas
Paso '1/9 Instalando programas (puede tardar varios minutos)'
Instalar 'Git.Git'
Instalar 'OpenJS.NodeJS.LTS'
Instalar 'MariaDB.Server' "/qn PASSWORD=$($claves.ROOT) SERVICENAME=MariaDB"
Instalar 'CaddyServer.Caddy'
Instalar 'NSSM.NSSM'
Refrescar-Path
# Copias fijas de caddy y nssm para los servicios (los de winget viven en la carpeta del usuario)
Copy-Item (Get-Command caddy).Source "$Datos\bin\caddy.exe" -Force -ErrorAction SilentlyContinue
Copy-Item (Get-Command nssm).Source "$Datos\bin\nssm.exe" -Force -ErrorAction SilentlyContinue
if (-not (Test-Path "$Datos\bin\nssm.exe")) { throw 'No se encontro nssm.exe' }
$node = (Get-Command node).Source
$npm = (Get-Command npm.cmd).Source
$git = (Get-Command git).Source
$binMaria = (Get-ChildItem 'C:\Program Files\MariaDB*\bin\mysql.exe' | Sort-Object FullName -Descending | Select-Object -First 1).DirectoryName
if (-not $binMaria) { throw 'No se encontro MariaDB en C:\Program Files' }
$mysql = Join-Path $binMaria 'mysql.exe'
$mysqldump = Join-Path $binMaria 'mysqldump.exe'
$svcMaria = Get-Service | Where-Object { $_.Name -match 'MariaDB|MySQL' } | Select-Object -First 1
if ($svcMaria -and $svcMaria.Status -ne 'Running') { Start-Service $svcMaria.Name }

# ---- 2. Codigo
Paso '2/9 Descargando el sistema'
if (Test-Path "$Codigo\.git") {
  Ejecutar $git -C $Codigo pull --ff-only
} else {
  Ejecutar $git clone $Repo $Codigo
}

# ---- 3. Base de datos
Paso '3/9 Creando la base de datos'
$sql = "CREATE DATABASE IF NOT EXISTS sistema_informes CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; " +
       "CREATE USER IF NOT EXISTS 'sie'@'localhost' IDENTIFIED BY '$($claves.SIE)'; " +
       "ALTER USER 'sie'@'localhost' IDENTIFIED BY '$($claves.SIE)'; " +
       "GRANT ALL PRIVILEGES ON sistema_informes.* TO 'sie'@'localhost'; FLUSH PRIVILEGES;"
Ejecutar $mysql -u root "-p$($claves.ROOT)" -e $sql
Ejecutar $mysql -u sie "-p$($claves.SIE)" sistema_informes -e "source $($Codigo -replace '\\','/')/backend/db/schema.sql"

# ---- 4. Backend
Paso '4/9 Instalando el backend'
Push-Location "$Codigo\backend"
Ejecutar $npm ci --omit=dev --no-audit --no-fund
$envArchivo = "$Codigo\backend\.env"
if (-not (Test-Path $envArchivo)) {
  Escribir-Archivo $envArchivo @"
NODE_ENV=production
PORT=5000
MYSQL_HOST=localhost
MYSQL_PORT=3306
MYSQL_USER=sie
MYSQL_PASSWORD=$($claves.SIE)
MYSQL_DATABASE=sistema_informes
JWT_SECRET=$($claves.JWT)
CORS_ORIGIN=http://localhost
APP_URL=http://localhost
# Correo (opcional): RESEND_API_KEY=re_... y MAIL_FROM=SIE <avisos@dominio-verificado>
"@
  Proteger $envArchivo
} else {
  Write-Host '    .env ya existe: se deja como esta'
}

# ---- 5. Primer gestor (solo si todavia no hay ninguno)
Paso '5/9 Cuenta del primer gestor'
$hayGestor = & $mysql -u sie "-p$($claves.SIE)" sistema_informes -N -e "SELECT COUNT(*) FROM usuarios WHERE rol='gestor'"
if ([int]$hayGestor -gt 0) {
  Write-Host '    Ya hay un gestor: se saltea'
} else {
  $email = Read-Host 'Email del gestor'
  $nombre = Read-Host 'Nombre'
  $apellido = Read-Host 'Apellido'
  & $node scripts/crear-gestor.js $email $nombre $apellido
  if ($LASTEXITCODE -ne 0) { Aviso 'No se pudo crear el gestor (ver el mensaje de arriba). Se puede crear despues con: node scripts/crear-gestor.js <email> <nombre> <apellido>' }
}
Pop-Location

# ---- 6. Backend como servicio
Paso '6/9 Dejando el backend como servicio de Windows (SIE)'
Servicio 'SIE' $node @("$Codigo\backend\index.js") "$Codigo\backend"

# ---- 7. Pagina
Paso '7/9 Compilando la pagina'
Push-Location "$Codigo\frontend"
Ejecutar $npm ci --no-audit --no-fund
$env:REACT_APP_API_URL = '/api'
Ejecutar $npm run build
Pop-Location

# ---- 8. Caddy (sirve la pagina y pasa /api al backend)
Paso '8/9 Publicando la pagina con Caddy (puerto 80)'
$caddyfile = Join-Path $Datos 'Caddyfile'
if (-not (Test-Path $caddyfile)) {
  Escribir-Archivo $caddyfile @"
# Para usar un dominio con HTTPS, cambiar ":80" por el dominio (ej. sie.et35.edu.ar)
:80 {
    handle /api/* {
        reverse_proxy 127.0.0.1:5000
    }
    handle {
        root * $($Codigo -replace '\\','/')/frontend/dist
        try_files {path} /index.html
        file_server
    }
}
"@
}
Servicio 'Caddy' "$Datos\bin\caddy.exe" @('run', '--config', $caddyfile, '--adapter', 'caddyfile') $Datos
if (-not (Get-NetFirewallRule -Name 'SIE-web' -ErrorAction SilentlyContinue)) {
  New-NetFirewallRule -Name 'SIE-web' -DisplayName 'SIE (HTTP/HTTPS)' -Direction Inbound -Protocol TCP -LocalPort 80, 443 -Action Allow | Out-Null
}

# ---- 9. Energia y backups
Paso '9/9 Energia y backup diario'
powercfg /change standby-timeout-ac 0
powercfg /change hibernate-timeout-ac 0
$cnf = Join-Path $Datos 'backup.cnf'
Escribir-Archivo $cnf "[client]`r`nuser=sie`r`npassword=$($claves.SIE)`r`n"
Proteger $cnf
$scriptBackup = Join-Path $Datos 'backup.ps1'
Escribir-Archivo $scriptBackup @"
`$archivo = '$Datos\backups\sie-' + (Get-Date -Format 'yyyy-MM-dd') + '.sql'
& '$mysqldump' --defaults-extra-file='$cnf' --single-transaction --result-file="`$archivo" sistema_informes
Get-ChildItem '$Datos\backups\*.sql' | Where-Object LastWriteTime -lt (Get-Date).AddDays(-30) | Remove-Item
"@
$accion = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$scriptBackup`""
$disparador = New-ScheduledTaskTrigger -Daily -At 2am
Register-ScheduledTask -TaskName 'SIE backup' -Action $accion -Trigger $disparador -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $scriptBackup

# ---- Comprobacion final
Start-Sleep -Seconds 3
$ok = $false
try { $ok = (Invoke-WebRequest 'http://localhost/' -UseBasicParsing -TimeoutSec 10).StatusCode -eq 200 } catch {}
$ips = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.*' }).IPAddress

Write-Host ''
if ($ok) { Write-Host 'SIE instalado y funcionando.' -ForegroundColor Green } else { Write-Host "La instalacion termino pero la pagina no respondio. Revisar $Datos\logs" -ForegroundColor Red }
Write-Host "  En esta PC:            http://localhost"
$ips | ForEach-Object { Write-Host "  Desde la red interna:  http://$_" }
Write-Host "  Contrasenas de la base: $archivoClaves"
Write-Host "  Logs:                   $Datos\logs"
Write-Host "  Backups (2 AM):         $Datos\backups"
Write-Host '  Para actualizar el sistema, volver a correr este mismo comando.'
