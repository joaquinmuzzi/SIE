# Instalar SIE en un servidor propio de la escuela

Esta guía explica cómo poner el Sistema de Informes Escolares (SIE) en un servidor de la escuela, en lugar de Railway y Netlify. Está pensada para la persona que administra ese servidor.

> Probado con Node.js 24 y MariaDB 10.11 sobre una base vacía: se crea el esquema, se crea el primer gestor, se ingresa y se cambia la contraseña.

---

## 0. Antes de empezar: ¿el servidor sirve?

Respondé estas preguntas. Si alguna da "no", conviene resolverla antes de instalar (o seguir en la nube).

| Pregunta | Por qué importa |
|---|---|
| ¿Se puede entrar desde **fuera** de la escuela (internet)? | Alumnos y familias ven los informes y presentan el descargo desde su casa. Un servidor que solo funciona en la red interna **no alcanza**. |
| ¿Tiene (o puede tener) un **dominio** y **HTTPS**? Ej.: `sie.et35.edu.ar` | Sin HTTPS las contraseñas viajan sin cifrar. |
| ¿Se puede instalar **Node.js 18 o superior** y **MySQL 8 / MariaDB 10.6 o superior**? | Es todo lo que necesita el sistema. |
| ¿Está encendido **todo el día, todos los días**? | El sistema cierra informes y vence plazos de descargo de forma automática. |
| ¿Hay alguien que haga **backups** y lo reinicie si se cae? | Son datos de alumnos: no se pueden perder. |

Linux (Ubuntu/Debian) es lo más simple. Windows también funciona (ver la sección 9).

---

## 1. Cómo está armado

```
Navegador ──HTTPS──▶ Nginx (puerto 443, sie.et35.edu.ar)
                       ├── /        → archivos del frontend (carpeta dist/)
                       └── /api/... → backend Node.js (localhost:5000) ──▶ MySQL / MariaDB
```

- **Frontend:** React. Se compila una vez y queda como archivos estáticos.
- **Backend:** Node.js + Express. Es un proceso que tiene que estar siempre corriendo.
- **Base de datos:** MySQL o MariaDB.
- **Correo (opcional pero recomendado):** el sistema manda contraseñas temporales y avisos a alumnos y familias usando [Resend](https://resend.com).

---

## 2. Instalar los programas (Ubuntu / Debian)

```bash
sudo apt update
sudo apt install -y git nginx mariadb-server
# Node.js 20 LTS
curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -
sudo apt install -y nodejs
node -v   # debe decir v18 o más
```

---

## 3. Crear la base de datos

```bash
sudo mysql
```

```sql
CREATE DATABASE sistema_informes CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER 'sie'@'localhost' IDENTIFIED BY 'UNA-CLAVE-LARGA-Y-SEGURA';
GRANT ALL PRIVILEGES ON sistema_informes.* TO 'sie'@'localhost';
FLUSH PRIVILEGES;
EXIT;
```

---

## 4. Descargar el sistema y crear las tablas

```bash
sudo mkdir -p /opt/sie && sudo chown $USER /opt/sie
git clone https://github.com/joaquinmuzzi/SIE.git /opt/sie
cd /opt/sie/backend
npm ci --omit=dev
mysql -u sie -p sistema_informes < db/schema.sql
```

El resto de las tablas y columnas, y el catálogo de cursos (1° a 6° año), se crean solos la primera vez que arranca el backend.

---

## 5. Configurar el backend

Crear el archivo `/opt/sie/backend/.env`:

```ini
NODE_ENV=production
PORT=5000

# Base de datos (solo el nombre; si fuera una URL mysql://... también funciona)
MYSQL_HOST=localhost
MYSQL_PORT=3306
MYSQL_USER=sie
MYSQL_PASSWORD=UNA-CLAVE-LARGA-Y-SEGURA
MYSQL_DATABASE=sistema_informes

# Clave para firmar las sesiones. Generarla con:
#   node -e "console.log(require('crypto').randomBytes(48).toString('hex'))"
JWT_SECRET=pegar-aca-la-clave-generada

# Dirección pública del sistema (para los permisos del navegador y los links de los mails)
CORS_ORIGIN=https://sie.et35.edu.ar
APP_URL=https://sie.et35.edu.ar

# Correo (opcional). Sin esto no se mandan mails y el gestor ve la clave temporal en pantalla
RESEND_API_KEY=re_xxxxxxxx
MAIL_FROM=SIE - E.T. N.º 35 <avisos@et35.edu.ar>

# Plazos en días hábiles (opcional; estos son los valores por defecto)
DESCARGO_DIAS_HABILES=3
CIERRE_DIAS_HABILES=5
```

Proteger el archivo: `chmod 600 /opt/sie/backend/.env`.

---

## 6. Crear el primer gestor

No hay registro público: las cuentas las crea un gestor. La primera se crea por consola:

```bash
cd /opt/sie/backend
node scripts/crear-gestor.js rectoria@et35.edu.ar Nombre Apellido
```

Muestra una **contraseña temporal**. Con ella se ingresa al sistema y pide cambiarla. Desde ahí, el gestor da de alta al resto del personal y a los alumnos desde **Usuarios**.

---

## 7. Dejar el backend siempre corriendo

Con `systemd`, crear `/etc/systemd/system/sie.service`:

```ini
[Unit]
Description=SIE - Sistema de Informes Escolares
After=network.target mariadb.service

[Service]
WorkingDirectory=/opt/sie/backend
ExecStart=/usr/bin/node index.js
Restart=always
User=www-data
EnvironmentFile=/opt/sie/backend/.env

[Install]
WantedBy=multi-user.target
```

```bash
sudo chown -R www-data /opt/sie/backend
sudo systemctl daemon-reload
sudo systemctl enable --now sie
sudo systemctl status sie          # debe decir "active (running)"
journalctl -u sie -f               # ver los mensajes del sistema
```

---

## 8. Compilar el frontend y publicarlo con Nginx

```bash
cd /opt/sie/frontend
npm ci
REACT_APP_API_URL=https://sie.et35.edu.ar/api npm run build
sudo mkdir -p /var/www/sie && sudo cp -r dist/* /var/www/sie/
```

Crear `/etc/nginx/sites-available/sie`:

```nginx
server {
    listen 80;
    server_name sie.et35.edu.ar;

    root /var/www/sie;
    index index.html;

    # La aplicación maneja sus propias rutas (/login, /usuarios, ...)
    location / {
        try_files $uri /index.html;
    }

    # El backend
    location /api/ {
        proxy_pass http://127.0.0.1:5000;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

```bash
sudo ln -s /etc/nginx/sites-available/sie /etc/nginx/sites-enabled/
sudo nginx -t && sudo systemctl reload nginx
# HTTPS gratuito con Let's Encrypt (el dominio tiene que apuntar a este servidor)
sudo apt install -y certbot python3-certbot-nginx
sudo certbot --nginx -d sie.et35.edu.ar
```

Listo: entrar a `https://sie.et35.edu.ar` con la cuenta del paso 6.

---

## 9. Si el servidor es Windows

### Instalación automática (recomendada)

1. Instalar **MySQL Server 8** ([MySQL Installer](https://dev.mysql.com/downloads/installer/), opción "Server only") o **MariaDB** ([mariadb.org](https://mariadb.org/download/)) y anotar la clave de root. También **Git** ([git-scm.com](https://git-scm.com)).
2. Descargar el sistema: `git clone https://github.com/joaquinmuzzi/SIE.git C:\sie`
3. Doble clic en **`C:\sie\INSTALAR.bat`** y aceptar el permiso de administrador.

El instalador (`instalador/instalar.ps1`):

- instala Node.js con winget si falta;
- crea la base `sistema_informes` y el usuario `sie` con una clave aleatoria (pide la clave de root solo la primera vez), carga las tablas y escribe `backend\.env`;
- compila la página; el backend la sirve en **http://localhost:8080** (no hace falta Caddy ni NSSM);
- pide los datos del primer gestor si todavía no hay ninguno y muestra su contraseña temporal;
- crea la tarea programada **"SIE - Sistema de Informes Escolares"**, que arranca el sistema al prender la PC (aunque nadie inicie sesión) y lo vuelve a levantar si se cae; evita que la PC se suspenda enchufada;
- deja un acceso directo **"SIE - Informes Escolares"** en el escritorio.

Se puede volver a correr cuando se quiera: lo que ya está hecho se saltea. Para **actualizar**: `cd C:\sie; git pull` y de nuevo `INSTALAR.bat`. Otro puerto: `INSTALAR.bat -Puerto 8090`.

Útil después de instalar:

| Qué | Cómo |
|---|---|
| Ver si está corriendo | `Get-ScheduledTask "SIE - Sistema de Informes Escolares"` (State: Running) |
| Ver el log | `Get-Content C:\sie\logs\sie.log -Tail 30` |
| Reiniciarlo | `Stop-ScheduledTask "SIE - Sistema de Informes Escolares"; Start-ScheduledTask "SIE - Sistema de Informes Escolares"` |
| Sacar el arranque automático | `Unregister-ScheduledTask "SIE - Sistema de Informes Escolares" -Confirm:$false` |

### Instalación a mano

Los pasos son los mismos que en Linux, cambiando las herramientas:

- Instalar [Node.js LTS](https://nodejs.org) y [MariaDB](https://mariadb.org/download/) (o MySQL 8).
- Crear la base y el usuario con el cliente `mysql` (paso 3) y cargar `db\schema.sql` (paso 4).
- Para que el backend corra como servicio de Windows: [NSSM](https://nssm.cc) → `nssm install SIE "C:\Program Files\nodejs\node.exe" index.js`, con la carpeta de inicio en `backend`.
- Para servir el frontend y HTTPS: [Caddy](https://caddyserver.com) es lo más simple (obtiene el certificado solo). Ejemplo de `Caddyfile`:

  ```
  sie.et35.edu.ar {
      handle /api/* {
          reverse_proxy 127.0.0.1:5000
      }
      handle {
          root * C:\sie\dist
          try_files {path} /index.html
          file_server
      }
  }
  ```

---

## 10. Correo

Para que lleguen las contraseñas temporales y los avisos a las familias:

1. Crear una cuenta en [resend.com](https://resend.com) con un mail de la escuela.
2. Verificar el dominio de la escuela (Resend indica los registros DNS a agregar).
3. Crear una API key y ponerla en `RESEND_API_KEY`; en `MAIL_FROM` usar una dirección de ese dominio.
4. Reiniciar: `sudo systemctl restart sie`.

El plan gratuito tiene límite diario de envíos (alrededor de 100 por día): al dar de alta a muchos alumnos juntos puede hacer falta repartir la carga en varios días o usar un plan pago.

---

## 11. Backups (obligatorio)

Copia diaria de la base, guardando las últimas 30. Agregar con `sudo crontab -e`:

```cron
0 2 * * * mysqldump -u sie -p'UNA-CLAVE-LARGA-Y-SEGURA' sistema_informes | gzip > /var/backups/sie-$(date +\%F).sql.gz && find /var/backups -name 'sie-*.sql.gz' -mtime +30 -delete
```

Copiar esos archivos también **fuera del servidor** (un disco externo o una unidad de Drive de la escuela). Para restaurar:

```bash
gunzip -c /var/backups/sie-2027-03-15.sql.gz | mysql -u sie -p sistema_informes
```

---

## 12. Actualizar el sistema

```bash
cd /opt/sie && git pull
cd backend && npm ci --omit=dev && sudo systemctl restart sie     # migra la base solo
cd ../frontend && npm ci && REACT_APP_API_URL=https://sie.et35.edu.ar/api npm run build && sudo cp -r dist/* /var/www/sie/
```

Hacer un backup antes de cada actualización.

---

## 13. Problemas frecuentes

| Síntoma | Causa probable |
|---|---|
| La página carga pero no se puede iniciar sesión (no responde o da error de conexión) | `REACT_APP_API_URL` mal puesto al compilar, o el backend no está corriendo (`systemctl status sie`). |
| Error de CORS en la consola del navegador | `CORS_ORIGIN` no coincide exactamente con la dirección del sitio (con `https://`, sin `/` al final). |
| Al recargar una página da 404 | Falta `try_files $uri /index.html;` en Nginx. |
| "Error conectando a MySQL" en `journalctl -u sie` | Datos de `MYSQL_*` en `.env` o la base no está encendida. |
| No llegan los mails | Falta `RESEND_API_KEY`/`MAIL_FROM`, el dominio no está verificado o se llegó al límite diario. |

---

## Alternativa: esquema mixto

Si el servidor de la escuela no tiene acceso desde internet pero quieren tener los datos en la escuela, se puede dejar **la base de datos** en el servidor propio y el backend y frontend en la nube. Requiere abrir el puerto de MySQL solo para el backend en la nube (con usuario y clave propios y, de ser posible, conexión cifrada). Es más delicado de configurar: en general conviene una de las dos opciones completas.
