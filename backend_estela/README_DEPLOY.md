# Despliegue en Hosting Compartido (cPanel · PHP 8.1+ · MySQL / MariaDB)

Esta guía te permite importar la base de datos en **phpMyAdmin** y desplegar la API ligera de **Estela** en tu hosting compartido sin necesidad de Composer ni servidor dedicado.

---

## Requisitos del hosting
- **PHP 8.1 o superior** con extensiones `pdo_mysql`, `json` y `curl` (estándar en cPanel).
- **MySQL 8.0+ o MariaDB 10.4+**.
- **HTTPS (SSL)** activo en el subdominio (ej. `https://api.tudominio.com`) — obligatorio en Android para peticiones seguras.

---

## Paso 1 — Crear la base de datos e importar `estela_schema.sql`

1. Ingresa a **cPanel → Bases de datos MySQL** (o *MySQL Database Wizard*):
   - Crea una base de datos (ej. `tuusuario_estela`).
   - Crea un usuario MySQL con contraseña fuerte y asígnale **Todos los privilegios** sobre esa base de datos.
2. Abre **cPanel → phpMyAdmin**:
   - Selecciona la base de datos creada en el panel izquierdo.
   - Ve a la pestaña **Importar**.
   - Selecciona el archivo `backend_estela/database/estela_schema.sql`.
   - Pulsa **Importar / Continuar**.
3. Verifica que aparezcan las **10 tablas**:
   - `users`, `devices`, `subscriptions`, `app_config`, `motorcycles`, `odometer_anchors`, `fuel_logs`, `trip_sessions`, `maintenance_reminders`, `places`.
4. Comprueba en `app_config` que existan los registros iniciales (`ads_enabled_free = 1`, `min_app_version = '1.0.0'`, `beta_message = ''`, etc.).

---

## Paso 2 — Subir los archivos de la API a tu hosting

Recomendación de seguridad: coloca `.env` **fuera de `public_html`** o en la carpeta padre de la raíz web del subdominio.

### Opción recomendada (subdominio `api.tudominio.com`)
1. En **cPanel → Dominios**, crea el subdominio `api.tudominio.com` apuntando a `/home/tuusuario/estela_backend/src`.
2. Sube:
   - Todo el contenido de `backend_estela/src/` dentro de `/home/tuusuario/estela_backend/src/` (incluyendo `.htaccess`).
   - Copia `backend_estela/.env.example` como `/home/tuusuario/estela_backend/.env` (un nivel arriba del `DocumentRoot`, invisible vía web).
3. Edita `/home/tuusuario/estela_backend/.env` con tus datos reales:
   ```dotenv
   APP_ENV=production
   APP_DEBUG=false
   APP_VERSION=1.0.0
   DB_HOST=localhost
   DB_PORT=3306
   DB_DATABASE=tuusuario_estela
   DB_USERNAME=tuusuario_estela_user
   DB_PASSWORD=TU_CLAVE_SEGURA
   JWT_SECRET=GENERA_64_CARACTERES_ALEATORIOS_UNICOS
   GOOGLE_WEB_CLIENT_ID=TU_CLIENT_ID.apps.googleusercontent.com
   CORS_ALLOW_ORIGIN=*
   ```
   > **Nota de seguridad (`.gitignore`):** `backend_estela/.gitignore` ignora `.env`, `.env.*`, logs y respaldos `.sql`. Nunca versiones `.env` ni credenciales reales en Git.

### Opción alternativa (subcarpeta dentro de `public_html/estela_api`)
1. Sube el contenido de `backend_estela/src/` a `public_html/estela_api/`.
2. Coloca `.env` en `public_html/estela_api/.env` (el archivo `.htaccess` incluido bloquea el acceso HTTP a `.env` con `403 Forbidden`).
3. Las rutas quedarán disponibles en `https://tudominio.com/estela_api/api/health`.

---

## Paso 3 — Probar `GET /api/health`

### Desde navegador o `curl`
```bash
curl -i https://api.tudominio.com/api/health
```

### Desde Windows PowerShell
```powershell
Invoke-RestMethod -Uri "https://api.tudominio.com/api/health" -Method Get
```

### Respuesta esperada (`200 OK`)
```json
{
  "ok": true,
  "service": "estela-api",
  "version": "1.0.0",
  "env": "production",
  "database": "connected",
  "server_time_utc": "2026-12-23T13:30:00Z"
}
```

### Prueba rápida adicional de `POST /api/device/status` (sin login)
```powershell
$body = @{
  device_uuid = "test-device-0001"
  platform = "android"
  app_version = "1.0.0"
} | ConvertTo-Json

Invoke-RestMethod -Uri "https://api.tudominio.com/api/device/status" -Method Post -ContentType "application/json" -Body $body
```

---

## Prueba local rápida (si tienes PHP instalado)
```powershell
cd backend_estela
Copy-Item .env.example .env
# Edita .env con tu MySQL local
php -S 127.0.0.1:8080 -t src src/index.php
# En otra terminal:
Invoke-RestMethod -Uri "http://127.0.0.1:8080/api/health" -Method Get
```
