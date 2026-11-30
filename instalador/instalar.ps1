# Instalador de SIE para una PC con Windows 10/11 (uso en localhost, como servidor de la escuela).
# Se corre con INSTALAR.bat (doble clic) desde la carpeta del repositorio. Se puede volver a correr:
# lo que ya esta hecho se saltea, y sirve para actualizar despues de un "git pull".
#
# Necesita MySQL 8+ o MariaDB 10.6+ ya instalado (pide la clave de root solo la primera vez).
# Instala Node.js con winget si falta. No usa Caddy ni NSSM: el backend sirve la pagina y una
# tarea programada de Windows lo arranca al prender la PC y lo reinicia si se cae.
param(
  [int]$Puerto = 8080,
  [string]$MysqlBin = '',
  [int]$MysqlPuerto = 3306,
  [switch]$SinServicio,      # no registra la tarea de inicio (para pruebas)
  [switch]$SinAccesoDirecto
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$OutputEncoding = New-Object Text.UTF8Encoding $false   # el SQL se manda a mysql en UTF-8

$Raiz = Split-Path -Parent $PSScriptRoot
$Backend = Join-Path $Raiz 'backend'
$Frontend = Join-Path $Raiz 'frontend'
$Servicio = Join-Path $Raiz 'servicio'
$Logs = Join-Path $Raiz 'logs'
$EnvArchivo = Join-Path $Backend '.env'
$Url = "http://localhost:$Puerto"
$Tarea = 'SIE - Sistema de Informes Escolares'

function Paso($t) { Write-Host "`n==> $t" -ForegroundColor Cyan }
function Ok($t) { Write-Host "    $t" -ForegroundColor Green }
function Aviso($t) { Write-Host "    $t" -ForegroundColor Yellow }
function Fallar($t) { throw $t }
function Refrescar-Path {
  $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}
function Escribir($ruta, $texto) { [IO.File]::WriteAllText($ruta, $texto, (New-Object Text.UTF8Encoding $false)) }
function Clave-Aleatoria($largo = 24) {
  $c = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
  -join (1..$largo | ForEach-Object { $c | Get-Random })
}
function Es-Admin {
  ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---- .env: lectura y escritura conservando lo que ya tenga
function Leer-Env {
  $d = [ordered]@{}
  if (Test-Path $EnvArchivo) {
    Get-Content $EnvArchivo | Where-Object { $_ -match '^\s*([A-Z_][A-Z0-9_]*)\s*=(.*)$' } | ForEach-Object { $d[$Matches[1]] = $Matches[2].Trim() }
  }
  return $d
}
function Guardar-Env($d) {
  Escribir $EnvArchivo ((($d.Keys | ForEach-Object { "$_=$($d[$_])" }) -join "`r`n") + "`r`n")
}

# ---- MySQL: las claves van en un archivo temporal, nunca en la linea de comandos
function Archivo-Mysql($usuario, $clave) {
  $f = [IO.Path]::GetTempFileName()
  Escribir $f "[client]`r`nuser=$usuario`r`npassword=`"$clave`"`r`nhost=127.0.0.1`r`nport=$MysqlPuerto`r`n"
  return $f
}
function Sql($cnf, $consulta, $base = '') {
  $a = @("--defaults-extra-file=$cnf", '-N', '-B')
  if ($base) { $a += $base }
  # Avisos por stderr (p. ej. "Deprecated program name" de MariaDB) no deben cortar el script
  $ErrorActionPreference = 'Continue'
  $todo = $consulta | & $script:Mysql @a 2>&1
  $codigo = $LASTEXITCODE
  $errores = @($todo | Where-Object { $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { $_.ToString() })
  $salida = @($todo | Where-Object { $_ -isnot [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
  if ($codigo -ne 0) { throw (($errores + $salida) -join ' ').Trim() }
  return $salida
}
function Probar-Mysql($cnf) {
  try { Sql $cnf 'SELECT 1;' | Out-Null; return $true } catch { return $false }
}

Write-Host 'Instalador de SIE - Sistema de Informes Escolares' -ForegroundColor Green
Write-Host "Carpeta: $Raiz"
if (-not $SinServicio -and -not (Es-Admin)) { Fallar 'Hay que correrlo como administrador (usa INSTALAR.bat).' }
if (-not (Test-Path (Join-Path $Backend 'index.js'))) { Fallar "No encuentro backend\index.js en $Raiz" }

# ---------------------------------------------------------------- 1. Node.js
Paso 'Node.js'
Refrescar-Path
if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
  Aviso 'No esta instalado: lo instalo con winget...'
  winget install -e --id OpenJS.NodeJS.LTS --silent --accept-package-agreements --accept-source-agreements
  Refrescar-Path
  if (-not (Get-Command node -ErrorAction SilentlyContinue)) { Fallar 'No se pudo instalar Node.js. Bajalo de https://nodejs.org (LTS), instalalo y volve a correr el instalador.' }
}
$Node = (Get-Command node).Source
$version = (& $Node -v)
if ([int]($version -replace '^v(\d+).*', '$1') -lt 18) { Fallar "Node.js $version es muy viejo: hace falta 18 o superior." }
Ok "Node.js $version"
$Npm = Join-Path (Split-Path $Node) 'npm.cmd'

# ---------------------------------------------------------------- 2. MySQL / MariaDB
Paso 'Base de datos (MySQL / MariaDB)'
if (-not $MysqlBin) {
  $candidatos = @()
  $cmd = Get-Command mysql -ErrorAction SilentlyContinue
  if ($cmd) { $candidatos += $cmd.Source }
  $candidatos += Get-ChildItem 'C:\Program Files\MySQL\MySQL Server*\bin\mysql.exe', 'C:\Program Files\MariaDB*\bin\mysql.exe' -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | ForEach-Object FullName
  $MysqlBin = $candidatos | Select-Object -First 1
}
if (-not $MysqlBin -or -not (Test-Path $MysqlBin)) {
  Fallar 'No encuentro MySQL ni MariaDB. Instala MySQL Server 8 (https://dev.mysql.com/downloads/installer/) o MariaDB (https://mariadb.org/download/) y volve a correr el instalador.'
}
$script:Mysql = $MysqlBin
Ok "Cliente: $MysqlBin"
# El servicio de la base tiene que arrancar solo con Windows
Get-Service | Where-Object { $_.Name -match '^(mysql|mariadb)' } | ForEach-Object {
  if (Es-Admin) { Set-Service $_.Name -StartupType Automatic }
  if ($_.Status -ne 'Running') { Start-Service $_.Name }
  Ok "Servicio $($_.Name): automatico y en marcha"
}

$envActual = Leer-Env
$base = if ($envActual['MYSQL_DATABASE'] -and $envActual['MYSQL_DATABASE'] -notmatch '^mysqls?://') { $envActual['MYSQL_DATABASE'] } else { 'sistema_informes' }
$usuario = if ($envActual['MYSQL_USER']) { $envActual['MYSQL_USER'] } else { 'sie' }
$clave = $envActual['MYSQL_PASSWORD']
$cnf = $null
if ($clave) { $cnf = Archivo-Mysql $usuario $clave }

if (-not $cnf -or -not (Probar-Mysql $cnf)) {
  if ($cnf) { Remove-Item $cnf -Force; Aviso "La clave de '$usuario' guardada en backend\.env no funciona: la vuelvo a generar." }
  if ($env:SIE_MYSQL_ROOT_PASSWORD) {
    $claveRoot = $env:SIE_MYSQL_ROOT_PASSWORD   # instalacion automatizada
  } else {
    $seguro = Read-Host "Clave de root de MySQL/MariaDB (la que pusiste al instalarlo; Enter si no tiene)" -AsSecureString
    $claveRoot = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($seguro))
  }
  $cnfRoot = Archivo-Mysql 'root' $claveRoot
  try {
    if (-not (Probar-Mysql $cnfRoot)) { Fallar 'La clave de root no es correcta.' }
    $usuario = 'sie'
    $clave = Clave-Aleatoria
    Sql $cnfRoot @"
CREATE DATABASE IF NOT EXISTS ``$base`` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'sie'@'localhost' IDENTIFIED BY '$clave';
ALTER USER 'sie'@'localhost' IDENTIFIED BY '$clave';
GRANT ALL PRIVILEGES ON ``$base``.* TO 'sie'@'localhost';
FLUSH PRIVILEGES;
"@ | Out-Null
  } finally { Remove-Item $cnfRoot -Force -ErrorAction SilentlyContinue }
  $cnf = Archivo-Mysql $usuario $clave
  if (-not (Probar-Mysql $cnf)) { Remove-Item $cnf -Force; Fallar "No pude entrar con el usuario '$usuario' recien creado." }
  Ok "Usuario '$usuario' y base '$base' listos"
} else {
  Ok "Conexion con el usuario '$usuario' correcta"
}

$existe = Sql $cnf "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name = '$base';"
if ([int]($existe | Select-Object -First 1) -eq 0) {
  Sql $cnf "CREATE DATABASE ``$base`` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;" | Out-Null
  Ok "Base '$base' creada"
}
& {
  $tablas = Sql $cnf "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$base' AND table_name = 'usuarios';"
  if ([int]($tablas | Select-Object -First 1) -eq 0) {
    Get-Content (Join-Path $Backend 'db\schema.sql') -Raw -Encoding UTF8 | ForEach-Object { Sql $cnf $_ $base } | Out-Null
    Ok 'Tablas creadas'
  } else {
    Ok 'Las tablas ya existen'
  }
}

# ---------------------------------------------------------------- 3. Configuracion (backend\.env)
Paso 'Configuracion'
$envNuevo = [ordered]@{}
foreach ($k in $envActual.Keys) { $envNuevo[$k] = $envActual[$k] }
$envNuevo['NODE_ENV'] = 'production'
$envNuevo['PORT'] = "$Puerto"
$envNuevo['MYSQL_HOST'] = 'localhost'
$envNuevo['MYSQL_PORT'] = "$MysqlPuerto"
$envNuevo['MYSQL_USER'] = $usuario
$envNuevo['MYSQL_PASSWORD'] = $clave
$envNuevo['MYSQL_DATABASE'] = $base
if (-not $envNuevo['JWT_SECRET'] -or $envNuevo['JWT_SECRET'].Length -lt 32) { $envNuevo['JWT_SECRET'] = (Clave-Aleatoria 64) }
$envNuevo['CORS_ORIGIN'] = $Url
$envNuevo['APP_URL'] = $Url
$envNuevo['FRONTEND_DIST'] = (Join-Path $Frontend 'dist')
Guardar-Env $envNuevo
Ok 'backend\.env actualizado'

# ---------------------------------------------------------------- 4. Dependencias y pagina
Paso 'Dependencias del backend (npm)'
Push-Location $Backend
try { & $Npm ci --omit=dev --no-audit --no-fund; if ($LASTEXITCODE -ne 0) { Fallar 'Fallo npm ci en backend' } } finally { Pop-Location }

Paso 'Compilando la pagina (puede tardar un par de minutos)'
Push-Location $Frontend
try {
  & $Npm ci --no-audit --no-fund; if ($LASTEXITCODE -ne 0) { Fallar 'Fallo npm ci en frontend' }
  $env:REACT_APP_API_URL = '/api'
  & $Npm run build; if ($LASTEXITCODE -ne 0) { Fallar 'Fallo la compilacion de la pagina' }
} finally { Remove-Item Env:REACT_APP_API_URL -ErrorAction SilentlyContinue; Pop-Location }
Ok 'Pagina compilada en frontend\dist'

# ---------------------------------------------------------------- 5. Primer gestor
Paso 'Cuenta de gestor'
# Las migraciones crean el resto de las columnas; crear-gestor.js las corre antes de crear la cuenta
$gestores = Sql $cnf "SELECT COUNT(*) FROM usuarios WHERE rol = 'gestor';" $base
if ([int]($gestores | Select-Object -First 1) -eq 0) {
  Write-Host '    No hay ningun gestor todavia. Vamos a crear el primero.'
  do { $mail = Read-Host '    Email' } until ($mail -match '^[^\s@]+@[^\s@]+\.[^\s@]+$')
  do { $nombre = Read-Host '    Nombre' } until ($nombre.Trim())
  $apellido = Read-Host '    Apellido'
  Push-Location $Backend
  try { & $Node scripts\crear-gestor.js $mail $nombre $apellido; if ($LASTEXITCODE -ne 0) { Fallar 'No se pudo crear el gestor' } } finally { Pop-Location }
  Aviso 'Anota la contrasena temporal de arriba: la vas a necesitar para entrar.'
} else {
  Ok 'Ya hay un gestor'
}
Remove-Item $cnf -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- 6. Arranque automatico
New-Item -ItemType Directory -Force $Servicio, $Logs | Out-Null
$lanzador = Join-Path $Servicio 'iniciar-sie.cmd'
# Si node se cae (o MySQL todavia no arranco al prender la PC), espera 10 segundos y lo vuelve a levantar.
# Usa rutas relativas al propio archivo (%~dp0) para no depender de acentos en la ruta.
$nodeCmd = if ($Node -match '^[ -~]+$') { "`"$Node`"" } else { 'node' }
Escribir $lanzador (@"
@echo off
cd /d "%~dp0..\backend"
:inicio
echo [%date% %time%] Iniciando SIE >> "%~dp0..\logs\sie.log"
$nodeCmd index.js >> "%~dp0..\logs\sie.log" 2>&1
ping -n 11 127.0.0.1 > nul
goto inicio
"@ -replace "`r?`n", "`r`n")

if ($SinServicio) {
  Aviso 'Sin tarea de inicio (-SinServicio): para probar, corre servicio\iniciar-sie.cmd'
} else {
  Paso 'Arranque automatico al prender la PC'
  if (Get-ScheduledTask -TaskName $Tarea -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $Tarea -ErrorAction SilentlyContinue
  }
  # Por si quedo un node viejo de esta instalacion ocupando el puerto
  Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" | Where-Object { $_.CommandLine -like '*index.js*' -and $_.ExecutablePath -and (Get-Process -Id $_.ProcessId -ErrorAction SilentlyContinue) } |
    Where-Object { (Get-NetTCPConnection -OwningProcess $_.ProcessId -LocalPort $Puerto -State Listen -ErrorAction SilentlyContinue) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  if (Get-NetTCPConnection -LocalPort $Puerto -State Listen -ErrorAction SilentlyContinue) {
    Fallar "El puerto $Puerto esta ocupado por otro programa. Volve a correrlo con otro puerto: INSTALAR.bat -Puerto 8090"
  }
  $accion = New-ScheduledTaskAction -Execute $lanzador -WorkingDirectory $Backend
  $disparador = New-ScheduledTaskTrigger -AtStartup
  $ajustes = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
  $quien = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
  Register-ScheduledTask -TaskName $Tarea -Action $accion -Trigger $disparador -Settings $ajustes -Principal $quien -Force | Out-Null
  Start-ScheduledTask -TaskName $Tarea
  Ok "Tarea programada '$Tarea' creada: arranca sola con Windows"

  # Que la PC no se suspenda enchufada (si se duerme, la pagina deja de responder)
  powercfg /change standby-timeout-ac 0 | Out-Null
  powercfg /change hibernate-timeout-ac 0 | Out-Null
  Ok 'Suspension desactivada mientras la PC esta enchufada'
}

# ---------------------------------------------------------------- 7. Acceso directo
if (-not $SinAccesoDirecto) {
  Paso 'Acceso directo en el escritorio'
  $escritorio = if (Es-Admin) { [Environment]::GetFolderPath('CommonDesktopDirectory') } else { [Environment]::GetFolderPath('Desktop') }
  $icono = Join-Path $PSScriptRoot 'sie.ico'
  $acceso = Join-Path $escritorio 'SIE - Informes Escolares.url'
  Escribir $acceso "[InternetShortcut]`r`nURL=$Url/`r`nIconFile=$icono`r`nIconIndex=0`r`n"
  Ok $acceso
}

# ---------------------------------------------------------------- 8. Verificacion
if (-not $SinServicio) {
  Paso 'Esperando a que el sistema responda'
  $listo = $false
  foreach ($i in 1..30) {
    try { Invoke-WebRequest "$Url/" -UseBasicParsing -TimeoutSec 3 | Out-Null; $listo = $true; break } catch { Start-Sleep 2 }
  }
  if ($listo) {
    Ok "SIE esta funcionando en $Url"
    Start-Process "$Url/"
  } else {
    Aviso "Todavia no responde. Revisa el log: $Logs\sie.log"
  }
}

Write-Host "`nListo. Para entrar: $Url (o el acceso directo del escritorio)." -ForegroundColor Green
